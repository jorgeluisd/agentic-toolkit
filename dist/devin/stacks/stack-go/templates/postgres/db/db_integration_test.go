//go:build integration

package db

import (
	"context"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/jackc/pgx/v5"
	"github.com/stretchr/testify/require"

	"github.com/OWNER/REPO/internal/kernel/tenant"
	"github.com/OWNER/REPO/internal/platform/db/dbtest"
	"github.com/OWNER/REPO/internal/platform/migrate"
)

const (
	tenantA = "0190a000-0000-7000-8000-00000000000a"
	tenantB = "0190a000-0000-7000-8000-00000000000b"
	itemID  = "0190a000-0000-7000-8000-000000000001"
)

var items = []migrate.Migration{{Version: 1, Name: "items", SQL: `
CREATE TABLE items (
  tenant_id uuid NOT NULL,
  id uuid NOT NULL,
  n int NOT NULL,
  PRIMARY KEY (tenant_id, id)
);
ALTER TABLE items ENABLE ROW LEVEL SECURITY;
ALTER TABLE items FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON items
  USING (tenant_id = nullif(current_setting('app.tenant_id', true), '')::uuid)
  WITH CHECK (tenant_id = nullif(current_setting('app.tenant_id', true), '')::uuid);`}}

func id(t *testing.T, s string) tenant.ID {
	t.Helper()
	v, err := tenant.Parse(s)
	require.NoError(t, err)
	return v
}

func count(ctx context.Context, t *testing.T, tx pgx.Tx) int {
	t.Helper()
	var n int
	require.NoError(t, tx.QueryRow(ctx, "SELECT count(*) FROM items").Scan(&n))
	return n
}

func TestInTenant_IsolatesTenantsWithoutAWhereClause(t *testing.T) {
	ctx, pool := t.Context(), dbtest.New(t, items).App
	insert := func(tx pgx.Tx) error {
		_, err := tx.Exec(ctx, "INSERT INTO items VALUES ($1, $2, 0)", tenantA, itemID)
		return err
	}
	require.NoError(t, InTenant(ctx, pool, id(t, tenantA), insert))
	require.ErrorContains(t, InTenant(ctx, pool, id(t, tenantB), insert), "row-level security")

	require.NoError(t, ReadTenant(ctx, pool, id(t, tenantA), func(tx pgx.Tx) error {
		require.Equal(t, 1, count(ctx, t, tx))
		return nil
	}))
	require.NoError(t, InTenant(ctx, pool, id(t, tenantB), func(tx pgx.Tx) error {
		require.Equal(t, 0, count(ctx, t, tx))
		tag, err := tx.Exec(ctx, "UPDATE items SET n = 9")
		require.Zero(t, tag.RowsAffected())
		return err
	}))
}

func TestInTenant_TenantDiesWithTheTransaction(t *testing.T) {
	ctx, pool := t.Context(), dbtest.New(t, items).App
	require.NoError(t, InTenant(ctx, pool, id(t, tenantA), func(tx pgx.Tx) error {
		_, err := tx.Exec(ctx, "INSERT INTO items VALUES ($1, $2, 0)", tenantA, itemID)
		return err
	}))
	require.EqualValues(t, 1, pool.Stat().TotalConns(), "tiene que ser la misma conexión")
	require.NoError(t, InGlobal(ctx, pool, func(tx pgx.Tx) error {
		require.Equal(t, 0, count(ctx, t, tx))
		return nil
	}))
}

func TestReadTenant_CannotWrite(t *testing.T) {
	ctx, pool := t.Context(), dbtest.New(t, items).App
	err := ReadTenant(ctx, pool, id(t, tenantA), func(tx pgx.Tx) error {
		_, err := tx.Exec(ctx, "INSERT INTO items VALUES ($1, $2, 0)", tenantA, itemID)
		return err
	})
	require.ErrorContains(t, err, "read-only transaction")
}

func TestInTenant_RetriesConcurrentConflicts(t *testing.T) {
	ctx, pool := t.Context(), dbtest.New(t, items).App
	owner := id(t, tenantA)
	require.NoError(t, InTenant(ctx, pool, owner, func(tx pgx.Tx) error {
		_, err := tx.Exec(ctx, "INSERT INTO items VALUES ($1, $2, 0)", tenantA, itemID)
		return err
	}))

	const writers = 4
	var attempts atomic.Int32
	var snapshots, wg sync.WaitGroup
	snapshots.Add(writers)
	errs := make(chan error, writers)
	for range writers {
		wg.Go(func() {
			first := true
			errs <- InTenant(ctx, pool, owner, func(tx pgx.Tx) error {
				attempts.Add(1)
				var n int
				if err := tx.QueryRow(ctx, "SELECT n FROM items").Scan(&n); err != nil {
					return err
				}
				if first {
					first = false
					snapshots.Done()
					snapshots.Wait()
				}
				_, err := tx.Exec(ctx, "UPDATE items SET n = $1", n+1)
				return err
			})
		})
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		require.NoError(t, err)
	}
	require.NoError(t, ReadTenant(ctx, pool, owner, func(tx pgx.Tx) error {
		var n int
		require.NoError(t, tx.QueryRow(ctx, "SELECT n FROM items").Scan(&n))
		require.Equal(t, writers, n)
		return nil
	}))
	require.Greater(t, int(attempts.Load()), writers, "ningún conflicto: el test no ejercitó el reintento")
}
