package db

import (
	"errors"
	"fmt"
	"testing"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/stretchr/testify/require"

	"github.com/OWNER/REPO/internal/kernel/tenant"
)

func TestIsConflict(t *testing.T) {
	require.True(t, IsConflict(fmt.Errorf("commit: %w", &pgconn.PgError{Code: "40001"})))
	require.True(t, IsConflict(&pgconn.PgError{Code: "40P01"}))
	require.False(t, IsConflict(&pgconn.PgError{Code: "23505"}))
	require.False(t, IsConflict(errors.New("40001")))
}

func TestInTenant_RejectsZeroTenantBeforeTouchingTheDatabase(t *testing.T) {
	fn := func(pgx.Tx) error { t.Fatal("fn no tiene que correr"); return nil }
	require.ErrorIs(t, InTenant(t.Context(), nil, tenant.ID{}, fn), ErrNoTenant)
	require.ErrorIs(t, ReadTenant(t.Context(), nil, tenant.ID{}, fn), ErrNoTenant)
}

func TestNewPool_RequiresACA(t *testing.T) {
	_, err := NewPool(t.Context(), Config{Host: "db.example.com", Database: "app", User: "app_api"})
	require.ErrorIs(t, err, errNoCA)
}
