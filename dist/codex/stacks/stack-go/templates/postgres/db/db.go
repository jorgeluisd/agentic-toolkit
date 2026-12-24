// Package db arma el pool de Postgres (RDS) y las transacciones con tenant para
// RLS. Plantilla de stack-go para Postgres: copiar a internal/platform/db/.
package db

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"math/rand/v2"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/OWNER/REPO/internal/kernel/tenant"
)

const (
	maxAttempts   = 5
	firstBackoff  = 20 * time.Millisecond
	connLifetime  = 30 * time.Minute
	connIdleLimit = 5 * time.Minute

	sqlstateSerialization = "40001"
	sqlstateDeadlock      = "40P01"
)

var (
	ErrNoTenant = errors.New("db: transacción de tenant sin tenant")
	errNoCA     = errors.New("db: el PEM de la CA no tiene certificados")
)

type Config struct {
	Host     string
	Database string
	User     string
	Password string
	CA       []byte // bundle PEM de la CA de RDS, embebido con go:embed
}

// NewPool no abre conexiones: la primera consulta conecta, así el init de la
// Lambda no paga la red. TLS siempre verifica la CA y el nombre del servidor.
func NewPool(ctx context.Context, c Config) (*pgxpool.Pool, error) {
	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM(c.CA) {
		return nil, errNoCA
	}
	cfg, err := pgxpool.ParseConfig("sslmode=require")
	if err != nil {
		return nil, fmt.Errorf("db: config: %w", err)
	}
	cc := cfg.ConnConfig
	cc.Host, cc.Port, cc.Database, cc.User, cc.Password = c.Host, 5432, c.Database, c.User, c.Password
	cc.TLSConfig = &tls.Config{RootCAs: roots, ServerName: c.Host, MinVersion: tls.VersionTLS12}
	cc.Fallbacks = nil
	cfg.MaxConns = 2
	cfg.MaxConnLifetime = connLifetime
	cfg.MaxConnIdleTime = connIdleLimit
	return pgxpool.NewWithConfig(ctx, cfg)
}

type Beginner interface {
	BeginTx(ctx context.Context, opts pgx.TxOptions) (pgx.Tx, error)
}

// InTenant corre fn con el tenant fijado para RLS solo durante la transacción.
// Reintenta ante conflicto o deadlock: fn relee, muta y escribe adentro, y no
// tiene efectos afuera (nada de publicar eventos ni mandar mails).
func InTenant(ctx context.Context, db Beginner, t tenant.ID, fn func(pgx.Tx) error) error {
	return scoped(ctx, db, t, pgx.ReadWrite, fn)
}

// ReadTenant es InTenant para consultas: una escritura adentro falla.
func ReadTenant(ctx context.Context, db Beginner, t tenant.ID, fn func(pgx.Tx) error) error {
	return scoped(ctx, db, t, pgx.ReadOnly, fn)
}

func scoped(ctx context.Context, db Beginner, t tenant.ID, mode pgx.TxAccessMode, fn func(pgx.Tx) error) error {
	if t.IsZero() {
		return ErrNoTenant
	}
	return retry(ctx, db, mode, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, "SELECT set_config('app.tenant_id', $1, true)", t.String()); err != nil {
			return fmt.Errorf("db: fijar tenant: %w", err)
		}
		return fn(tx)
	})
}

// InGlobal es para tablas globales (tenants, rutas de webhooks). Sin tenant, RLS
// devuelve cero filas de las demás.
func InGlobal(ctx context.Context, db Beginner, fn func(pgx.Tx) error) error {
	return retry(ctx, db, pgx.ReadWrite, fn)
}

func retry(ctx context.Context, db Beginner, mode pgx.TxAccessMode, fn func(pgx.Tx) error) error {
	opts := pgx.TxOptions{IsoLevel: pgx.RepeatableRead, AccessMode: mode}
	backoff := firstBackoff
	for attempt := 1; ; attempt++ {
		err := pgx.BeginTxFunc(ctx, db, opts, fn)
		if err == nil || !IsConflict(err) || attempt == maxAttempts {
			return err
		}
		wait := backoff + rand.N(backoff) //nolint:gosec // G404: jitter de reintento, no es un secreto
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(wait):
		}
		backoff *= 2
	}
}

func IsConflict(err error) bool {
	var pgErr *pgconn.PgError
	return errors.As(err, &pgErr) && (pgErr.Code == sqlstateSerialization || pgErr.Code == sqlstateDeadlock)
}
