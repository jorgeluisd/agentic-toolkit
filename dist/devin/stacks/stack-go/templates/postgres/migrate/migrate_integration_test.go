//go:build integration

package migrate_test

import (
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/OWNER/REPO/internal/platform/db/dbtest"
	"github.com/OWNER/REPO/internal/platform/migrate"
)

func one(sql string) []migrate.Migration {
	return []migrate.Migration{{Version: 1, Name: "x", SQL: sql}}
}

// isolated es una tabla sana; cada caso de TestRun_RejectsLeaks agrega una fuga.
func isolated(table, columns string) string {
	const filter = `(tenant_id = nullif(current_setting('app.tenant_id', true), '')::uuid)`
	return `CREATE TABLE ` + table + ` (tenant_id uuid NOT NULL, id uuid NOT NULL, ` + columns + ` PRIMARY KEY (tenant_id, id));
ALTER TABLE ` + table + ` ENABLE ROW LEVEL SECURITY;
ALTER TABLE ` + table + ` FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON ` + table + ` USING ` + filter + ` WITH CHECK ` + filter + `;
`
}

func TestRun_RejectsLeaks(t *testing.T) {
	parents := isolated("parents", "")
	cases := map[string]struct{ sql, want string }{
		"table without tenant":     {`CREATE TABLE notes (id uuid PRIMARY KEY);`, "tabla notes: sin tenant_id"},
		"comment without a reason": {`CREATE TABLE notes (id uuid PRIMARY KEY); COMMENT ON TABLE notes IS 'tenant: global';`, "tabla notes: sin tenant_id"},
		"without rls":              {`CREATE TABLE notes (tenant_id uuid NOT NULL);`, "tabla notes: falta ENABLE o FORCE"},
		"without force":            {`CREATE TABLE notes (tenant_id uuid NOT NULL); ALTER TABLE notes ENABLE ROW LEVEL SECURITY;`, "tabla notes: falta ENABLE o FORCE"},
		"nullable tenant":          {parents + `ALTER TABLE parents DROP CONSTRAINT parents_pkey; ALTER TABLE parents ALTER tenant_id DROP NOT NULL;`, "tabla parents: tenant_id admite NULL"},
		"policy open to all":       {parents + `CREATE POLICY extra ON parents FOR SELECT USING (true);`, "política extra en parents"},
		"write policy open to all": {parents + `CREATE POLICY extra ON parents FOR INSERT WITH CHECK (true);`, "política extra en parents"},
		"foreign key without tenant": {parents + `CREATE UNIQUE INDEX parents_id ON parents (id);
COMMENT ON INDEX parents_id IS 'tenant: global — prueba';` + isolated("kids", "parent_id uuid REFERENCES parents (id),"), "clave foránea kids_parent_id_fkey"},
		"unique index across tenants": {isolated("kids", "code text UNIQUE,"), "índice único kids_code_key"},
		"view with owner rights":      {parents + `CREATE VIEW v AS SELECT * FROM parents;`, "vista v: falta"},
		"materialized view":           {parents + `CREATE MATERIALIZED VIEW mv AS SELECT * FROM parents;`, "vista materializada mv"},
		"security definer":            {`CREATE FUNCTION f() RETURNS int LANGUAGE sql SECURITY DEFINER AS 'SELECT 1';`, "función f: SECURITY DEFINER"},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			owner := dbtest.New(t, nil).Owner
			n, err := migrate.Run(t.Context(), owner, one(c.sql))
			require.ErrorContains(t, err, c.want)
			require.Zero(t, n)
			var left int
			require.NoError(t, owner.QueryRow(t.Context(), `SELECT count(*) FROM pg_class
				WHERE relnamespace = current_schema()::regnamespace AND relname IN ('notes', 'parents', 'kids', 'v', 'mv')`).Scan(&left))
			require.Zero(t, left, "la migración rechazada no deja nada creado")
		})
	}
}

func TestRun_AcceptsAnIsolatedSchemaAndDeclaredExceptions(t *testing.T) {
	db := dbtest.New(t, one(isolated("parents", "")+
		isolated("kids", "parent_id uuid NOT NULL, FOREIGN KEY (tenant_id, parent_id) REFERENCES parents (tenant_id, id),")+`
CREATE VIEW v WITH (security_invoker = true) AS SELECT * FROM kids;
CREATE TABLE tenants (id uuid PRIMARY KEY);
COMMENT ON TABLE tenants IS 'tenant: global — es la tabla de tenants';
CREATE POLICY relay ON parents FOR SELECT USING (true);
COMMENT ON POLICY relay ON parents IS 'tenant: global — prueba de excepción';`))
	require.NoError(t, migrate.VerifyTenancy(t.Context(), db.Owner))
}

func TestRun_AppliesOnceAndDetectsEditedMigrations(t *testing.T) {
	owner, ctx := dbtest.New(t, nil).Owner, t.Context()
	ms := append(one(isolated("parents", "")), migrate.Migration{
		Version: 2, Name: "idx",
		SQL: "-- migrate: no-transaction\nCREATE INDEX CONCURRENTLY parents_id ON parents (tenant_id, id)",
	})
	n, err := migrate.Run(ctx, owner, ms)
	require.NoError(t, err)
	require.Equal(t, 2, n)
	n, err = migrate.Run(ctx, owner, ms)
	require.NoError(t, err)
	require.Zero(t, n)

	ms[0].SQL += "\n-- editada"
	_, err = migrate.Run(ctx, owner, ms)
	require.ErrorContains(t, err, "cambió después de aplicarse")
}

func TestRun_APICannotTouchTheVersionTableNorDeleteByDefault(t *testing.T) {
	db := dbtest.New(t, one(isolated("parents", "")))
	_, err := db.App.Exec(t.Context(), "SELECT * FROM schema_migrations")
	require.ErrorContains(t, err, "permission denied")
	_, err = db.App.Exec(t.Context(), "DELETE FROM parents")
	require.ErrorContains(t, err, "permission denied")
}
