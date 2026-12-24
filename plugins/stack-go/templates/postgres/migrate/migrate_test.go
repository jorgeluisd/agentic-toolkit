package migrate

import (
	"testing"
	"testing/fstest"

	"github.com/stretchr/testify/require"
)

func TestCheck_RejectsWhatTheRunnerCannotGuarantee(t *testing.T) {
	cases := map[string]string{
		"empty after comments":        "-- nada\n",
		"own transaction":             "BEGIN;\nCREATE TABLE a (id uuid);\nCOMMIT;",
		"concurrently inside a tx":    "CREATE INDEX CONCURRENTLY a_idx ON a (tenant_id);",
		"two statements outside a tx": "-- migrate: no-transaction\nCREATE INDEX CONCURRENTLY a_idx ON a (id); SELECT 1;",
	}
	for name, sql := range cases {
		t.Run(name, func(t *testing.T) {
			require.Error(t, Check(Migration{Version: 1, Name: "x", SQL: sql}))
		})
	}
}

func TestCheck_AcceptsPostgresMigrations(t *testing.T) {
	for _, sql := range []string{
		"CREATE TABLE a (id uuid PRIMARY KEY); ALTER TABLE a ENABLE ROW LEVEL SECURITY;",
		"-- migrate: no-transaction\nCREATE INDEX CONCURRENTLY a_idx ON a (tenant_id);",
		"CREATE FUNCTION f() RETURNS int LANGUAGE plpgsql AS $$\nBEGIN\n  RETURN 1;\nEND $$;",
	} {
		require.NoError(t, Check(Migration{Version: 1, Name: "x", SQL: sql}), sql)
	}
}

func TestLoad_OrdersByVersionAndRejectsBadNames(t *testing.T) {
	fsys := fstest.MapFS{
		"m/0002_second.sql": {Data: []byte("SELECT 2")},
		"m/0001_first.sql":  {Data: []byte("SELECT 1")},
		"m/README.md":       {Data: []byte("ignorado")},
	}
	ms, err := Load(fsys, "m")
	require.NoError(t, err)
	require.Equal(t, []int64{1, 2}, []int64{ms[0].Version, ms[1].Version})

	fsys["m/0002_again.sql"] = &fstest.MapFile{Data: []byte("SELECT 2")}
	_, err = Load(fsys, "m")
	require.ErrorContains(t, err, "repetida")

	delete(fsys, "m/0002_again.sql")
	fsys["m/3_bad-name.sql"] = &fstest.MapFile{Data: []byte("SELECT 3")}
	_, err = Load(fsys, "m")
	require.ErrorContains(t, err, "NNNN_slug.sql")
}
