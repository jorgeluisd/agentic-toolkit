// Package dbtest da a cada test de integración un schema propio, migrado con el
// rol de migraciones y consultado con el rol de la API. Plantilla de stack-go
// para Postgres: copiar a internal/platform/db/dbtest/.
package dbtest

import (
	"context"
	"crypto/sha256"
	"fmt"
	"net/url"
	"os"
	"testing"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/OWNER/REPO/internal/platform/migrate"
)

var localHosts = map[string]bool{"localhost": true, "127.0.0.1": true, "::1": true, "postgres": true}

// DB: App es lo que usa el código (sujeto a RLS); Owner es el rol de migraciones.
type DB struct {
	App   *pgxpool.Pool
	Owner *pgx.Conn
}

// localURL frena el test si la variable apunta fuera de la máquina: los tests
// crean y borran schemas, y nunca deben tocar una base real.
func localURL(t *testing.T, env string) string {
	t.Helper()
	raw := os.Getenv(env)
	if raw == "" {
		t.Fatalf("%s vacío: docker compose up -d --wait", env)
	}
	u, err := url.Parse(raw)
	if err != nil || !localHosts[u.Hostname()] {
		t.Fatalf("%s tiene que apuntar a un Postgres local, no a %q", env, u.Hostname())
	}
	return raw
}

// New aplica ms en un schema nuevo. Con ms nil el schema queda vacío.
func New(t *testing.T, ms []migrate.Migration) DB {
	t.Helper()
	ctx := context.Background()
	appURL, ownerURL := localURL(t, "DATABASE_URL"), localURL(t, "MIGRATE_DATABASE_URL")
	schema := fmt.Sprintf("t_%.24x_%d", sha256.Sum256([]byte(t.Name())), os.Getpid())
	ident := pgx.Identifier{schema}.Sanitize()

	appCfg, err := pgxpool.ParseConfig(appURL)
	must(t, err)
	appCfg.ConnConfig.RuntimeParams["search_path"] = schema
	ownerCfg, err := pgx.ParseConfig(ownerURL)
	must(t, err)
	ownerCfg.RuntimeParams["search_path"] = schema

	owner, err := pgx.ConnectConfig(ctx, ownerCfg)
	must(t, err)
	t.Cleanup(func() {
		_, _ = owner.Exec(ctx, "DROP SCHEMA IF EXISTS "+ident+" CASCADE")
		_ = owner.Close(ctx)
	})
	_, err = owner.Exec(ctx, "DROP SCHEMA IF EXISTS "+ident+" CASCADE; CREATE SCHEMA "+ident+
		"; GRANT USAGE ON SCHEMA "+ident+" TO "+pgx.Identifier{appCfg.ConnConfig.User}.Sanitize())
	must(t, err)
	_, err = migrate.Run(ctx, owner, ms)
	must(t, err)

	app, err := pgxpool.NewWithConfig(ctx, appCfg)
	must(t, err)
	t.Cleanup(app.Close)
	refuseBypass(t, app)
	return DB{App: app, Owner: owner}
}

// Con un superusuario, RLS no aplica y los tests cross-tenant darían verde sin probar nada.
func refuseBypass(t *testing.T, app *pgxpool.Pool) {
	t.Helper()
	var bypass bool
	must(t, app.QueryRow(context.Background(),
		"SELECT rolsuper OR rolbypassrls FROM pg_roles WHERE rolname = current_user").Scan(&bypass))
	if bypass {
		t.Fatal("DATABASE_URL usa un rol que salta RLS: tiene que ser el rol de la API")
	}
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatalf("dbtest: %v", err)
	}
}
