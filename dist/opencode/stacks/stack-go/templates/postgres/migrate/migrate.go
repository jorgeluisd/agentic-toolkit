// Package migrate aplica migraciones SQL en Postgres, cada archivo en una
// transacción con su registro, y rechaza el esquema que no aísla tenants.
// Plantilla de stack-go para Postgres: copiar a internal/platform/migrate/.
package migrate

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io/fs"
	"path"
	"regexp"
	"sort"
	"strconv"
	"strings"

	"github.com/jackc/pgx/v5"
)

type Migration struct {
	Version int64
	Name    string
	SQL     string
}

func (m Migration) String() string { return fmt.Sprintf("%04d_%s", m.Version, m.Name) }

func (m Migration) checksum() string {
	sum := sha256.Sum256([]byte(m.SQL))
	return hex.EncodeToString(sum[:])
}

const (
	lockKey = 7_403_111 // advisory lock: dos deploys a la vez no migran en paralelo

	createVersionTable = `CREATE TABLE IF NOT EXISTS schema_migrations (
	version bigint PRIMARY KEY,
	name text NOT NULL,
	checksum text NOT NULL,
	applied_at timestamptz NOT NULL DEFAULT now()
)`
	// Los privilegios por defecto le darían a la API escritura sobre el registro.
	protectVersionTable = `DO $$ DECLARE r text; BEGIN
	FOR r IN SELECT DISTINCT grantee FROM information_schema.role_table_grants
		WHERE table_schema = current_schema() AND table_name = 'schema_migrations' AND grantee NOT IN (current_user, 'PUBLIC')
	LOOP EXECUTE format('REVOKE ALL ON schema_migrations FROM %I', r); END LOOP;
END $$`
	record = `INSERT INTO schema_migrations (version, name, checksum) VALUES ($1, $2, $3)`
)

var (
	fileName     = regexp.MustCompile(`^(\d{4,})_([a-z0-9_]+)\.sql$`)
	lineComment  = regexp.MustCompile(`--[^\n]*`)
	outsideTx    = regexp.MustCompile(`(?m)^-- migrate: no-transaction\s*$`)
	concurrently = regexp.MustCompile(`(?i)\bCONCURRENTLY\b`)
	txControl    = regexp.MustCompile(`(?im)^\s*(BEGIN|COMMIT|ROLLBACK|START\s+TRANSACTION)\s*;`)
)

func Load(fsys fs.FS, dir string) ([]Migration, error) {
	entries, err := fs.ReadDir(fsys, dir)
	if err != nil {
		return nil, err
	}
	seen := map[int64]string{}
	var ms []Migration
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".sql") {
			continue
		}
		m := fileName.FindStringSubmatch(e.Name())
		if m == nil {
			return nil, fmt.Errorf("migrate: %s no sigue NNNN_slug.sql", e.Name())
		}
		version, _ := strconv.ParseInt(m[1], 10, 64)
		if prev, dup := seen[version]; dup {
			return nil, fmt.Errorf("migrate: versión %d repetida en %s y %s", version, prev, e.Name())
		}
		seen[version] = e.Name()
		body, err := fs.ReadFile(fsys, path.Join(dir, e.Name()))
		if err != nil {
			return nil, err
		}
		ms = append(ms, Migration{Version: version, Name: m[2], SQL: string(body)})
	}
	sort.Slice(ms, func(i, j int) bool { return ms[i].Version < ms[j].Version })
	return ms, nil
}

// Check revisa el texto antes de tocar la base.
func Check(m Migration) error {
	sql := strings.TrimSpace(lineComment.ReplaceAllString(m.SQL, ""))
	noTx := outsideTx.MatchString(m.SQL)
	switch {
	case sql == "":
		return fmt.Errorf("migrate: %s está vacía", m)
	case txControl.MatchString(sql):
		return fmt.Errorf("migrate: %s abre o cierra una transacción: la maneja el runner", m)
	case concurrently.MatchString(sql) && !noTx:
		return fmt.Errorf("migrate: %s usa CONCURRENTLY: necesita la línea '-- migrate: no-transaction'", m)
	case noTx && strings.Contains(strings.TrimSuffix(sql, ";"), ";"):
		return fmt.Errorf("migrate: %s corre fuera de transacción: una sola sentencia", m)
	}
	return nil
}

// Run aplica lo pendiente. El esquema se verifica antes de cada commit, así que
// una tabla sin aislamiento nunca llega a existir.
func Run(ctx context.Context, conn *pgx.Conn, ms []Migration) (int, error) {
	for _, m := range ms {
		if err := Check(m); err != nil {
			return 0, err
		}
	}
	if _, err := conn.Exec(ctx, `SELECT pg_advisory_lock($1)`, lockKey); err != nil {
		return 0, fmt.Errorf("migrate: lock: %w", err)
	}
	defer func() { _, _ = conn.Exec(context.WithoutCancel(ctx), `SELECT pg_advisory_unlock($1)`, lockKey) }()
	if _, err := conn.Exec(ctx, createVersionTable+";"+protectVersionTable); err != nil {
		return 0, fmt.Errorf("migrate: tabla de versiones: %w", err)
	}
	done, err := appliedChecksums(ctx, conn)
	if err != nil {
		return 0, err
	}
	applied := 0
	for _, m := range ms {
		if sum, ok := done[m.Version]; ok {
			if sum != m.checksum() {
				return applied, fmt.Errorf("migrate: %s cambió después de aplicarse: corrige con una migración nueva", m)
			}
			continue
		}
		if err := apply(ctx, conn, m); err != nil {
			return applied, fmt.Errorf("migrate: %s: %w", m, err)
		}
		applied++
	}
	return applied, nil
}

func appliedChecksums(ctx context.Context, conn *pgx.Conn) (map[int64]string, error) {
	rows, err := conn.Query(ctx, `SELECT version, checksum FROM schema_migrations`)
	if err != nil {
		return nil, err
	}
	done := map[int64]string{}
	var version int64
	var sum string
	_, err = pgx.ForEachRow(rows, []any{&version, &sum}, func() error {
		done[version] = sum
		return nil
	})
	return done, err
}

func apply(ctx context.Context, conn *pgx.Conn, m Migration) error {
	if outsideTx.MatchString(m.SQL) {
		if _, err := conn.Exec(ctx, m.SQL); err != nil {
			return err
		}
		if err := VerifyTenancy(ctx, conn); err != nil {
			return err
		}
		_, err := conn.Exec(ctx, record, m.Version, m.Name, m.checksum())
		return err
	}
	return pgx.BeginFunc(ctx, conn, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `SET LOCAL lock_timeout = '5s'`); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, m.SQL); err != nil {
			return err
		}
		if err := VerifyTenancy(ctx, tx); err != nil {
			return err
		}
		_, err := tx.Exec(ctx, record, m.Version, m.Name, m.checksum())
		return err
	})
}
