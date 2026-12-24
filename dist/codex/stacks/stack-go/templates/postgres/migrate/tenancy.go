package migrate

import (
	"context"
	"fmt"
	"strings"

	"github.com/jackc/pgx/v5"
)

type Querier interface {
	Query(ctx context.Context, sql string, args ...any) (pgx.Rows, error)
}

// Cada SELECT devuelve lo que rompe el aislamiento en el schema actual. Una
// excepción se declara en la base: COMMENT ON ... IS 'tenant: global — <porqué>'.
const tenancyViolations = `
WITH tables AS (
  SELECT c.oid, c.relname, c.relrowsecurity, c.relforcerowsecurity,
         coalesce(obj_description(c.oid, 'pg_class'), '') LIKE 'tenant: global — _%' AS is_global,
         (SELECT a.attnum FROM pg_attribute a WHERE a.attrelid = c.oid AND a.attname = 'tenant_id' AND NOT a.attisdropped) AS tenant_col
  FROM pg_class c
  WHERE c.relnamespace = current_schema()::regnamespace AND c.relkind IN ('r', 'p') AND c.relname <> 'schema_migrations'
)
SELECT 'tabla ' || relname || ': sin tenant_id y sin comentario ''tenant: global — <porqué>''' AS violation
FROM tables WHERE tenant_col IS NULL AND NOT is_global
UNION ALL
SELECT 'tabla ' || relname || ': falta ENABLE o FORCE ROW LEVEL SECURITY'
FROM tables WHERE tenant_col IS NOT NULL AND NOT (relrowsecurity AND relforcerowsecurity)
UNION ALL
SELECT 'tabla ' || t.relname || ': tenant_id admite NULL'
FROM tables t JOIN pg_attribute a ON a.attrelid = t.oid AND a.attnum = t.tenant_col WHERE NOT a.attnotnull
UNION ALL
SELECT 'política ' || p.polname || ' en ' || t.relname || ': no filtra por app.tenant_id'
FROM pg_policy p JOIN tables t ON t.oid = p.polrelid
WHERE t.tenant_col IS NOT NULL AND p.polpermissive
  AND coalesce(obj_description(p.oid, 'pg_policy'), '') NOT LIKE 'tenant: global — _%'
  AND (coalesce(pg_get_expr(p.polqual, p.polrelid), 'app.tenant_id') NOT LIKE '%app.tenant_id%'
    OR coalesce(pg_get_expr(p.polwithcheck, p.polrelid), 'app.tenant_id') NOT LIKE '%app.tenant_id%')
UNION ALL
SELECT 'clave foránea ' || f.conname || ' en ' || t.relname || ': no incluye tenant_id de los dos lados'
FROM pg_constraint f JOIN tables t ON t.oid = f.conrelid JOIN tables r ON r.oid = f.confrelid
WHERE f.contype = 'f' AND t.tenant_col IS NOT NULL AND r.tenant_col IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM unnest(f.conkey, f.confkey) AS k(own, ref) WHERE k.own = t.tenant_col AND k.ref = r.tenant_col)
UNION ALL
SELECT 'índice único ' || c.relname || ' en ' || t.relname || ': no incluye tenant_id'
FROM pg_index i JOIN tables t ON t.oid = i.indrelid JOIN pg_class c ON c.oid = i.indexrelid
WHERE i.indisunique AND t.tenant_col IS NOT NULL AND NOT (t.tenant_col = ANY (i.indkey::int2[]))
  AND coalesce(obj_description(c.oid, 'pg_class'), '') NOT LIKE 'tenant: global — _%'
UNION ALL
SELECT 'vista ' || c.relname || ': falta WITH (security_invoker = true)'
FROM pg_class c WHERE c.relnamespace = current_schema()::regnamespace AND c.relkind = 'v'
  AND NOT coalesce(c.reloptions, '{}') && ARRAY['security_invoker=true', 'security_invoker=on', 'security_invoker=1']
UNION ALL
SELECT 'vista materializada ' || c.relname || ': RLS no aplica a una vista materializada'
FROM pg_class c WHERE c.relnamespace = current_schema()::regnamespace AND c.relkind = 'm'
  AND coalesce(obj_description(c.oid, 'pg_class'), '') NOT LIKE 'tenant: global — _%'
UNION ALL
SELECT 'función ' || p.proname || ': SECURITY DEFINER sin comentario ''tenant: global — <porqué>'''
FROM pg_proc p WHERE p.pronamespace = current_schema()::regnamespace AND p.prosecdef
  AND coalesce(obj_description(p.oid, 'pg_proc'), '') NOT LIKE 'tenant: global — _%'
ORDER BY 1`

// VerifyTenancy falla con la lista completa de lo que no aísla tenants.
func VerifyTenancy(ctx context.Context, q Querier) error {
	rows, err := q.Query(ctx, tenancyViolations)
	if err != nil {
		return fmt.Errorf("verificar aislamiento: %w", err)
	}
	found, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		return fmt.Errorf("verificar aislamiento: %w", err)
	}
	if len(found) > 0 {
		return fmt.Errorf("el esquema no aísla tenants:\n  %s", strings.Join(found, "\n  "))
	}
	return nil
}
