# multi-tenancy-postgres-rls

**Cuándo aplica (trigger de la entrada de Knowledge):** Solo proyectos Go sobre Postgres (RDS), no Aurora DSQL. Aislamiento por tenant con dos defensas: tenant.ID explícito y filtro en cada query, más RLS forzado que la base aplica aunque la query lo olvide. set_config por transacción, política fail-closed, verificación del catálogo que rechaza tablas, políticas, claves foráneas, índices únicos, vistas y funciones que filtran datos entre tenants, excepciones declaradas en la base, 404 entre tenants, webhooks y jobs por tenant y tests cross-tenant. Usar cuando se toca una tabla, política, query, repositorio, puerto, endpoint, webhook, job o el middleware de auth.

---

# Multi-tenancy con RLS en Postgres

**Cuál skill aplica:** esta si la base es Postgres; `multi-tenancy-app-level` si es Aurora DSQL, que no tiene RLS.

## 1. Dos defensas, ninguna opcional

```
JWT → auth.Principal.Tenant → cmd.Tenant → puerto(ctx, tenant.ID, ...)
  → db.InTenant(ctx, pool, t, fn)      set_config('app.tenant_id', t, true)
  → WHERE tenant_id = @tenant_id       defensa 1: la query
  → política tenant_isolation          defensa 2: la base
```

| Regla | Cómo se verifica |
|---|---|
| El tenant sale **solo** del token validado; nunca del body, la query string, la ruta ni un header | El OpenAPI no lo declara en ningún request; test de handler con un tenant ajeno en el body |
| Desde el adapter HTTP hacia adentro, `tenant.ID` es un argumento explícito | `TestPorts_TakeTenantAfterContext` (`templates/archtest/`) |
| Toda query filtra por `tenant_id` aunque RLS ya lo haga: usa el índice y sigue siendo correcta si una política se rompe | `TestQueries_FilterByTenant` |
| Todo acceso va en `db.InTenant` o `db.ReadTenant` | Sin tenant, RLS devuelve cero filas y rechaza las escrituras |
| Recurso de otro tenant → **404**, igual que uno que no existe | Test de integración de §5 |

En `templates/archtest/tenant_test.go` se pone `tenantColumn = "tenant_id"`.

`set_config(..., true)` dura lo que dura la transacción. Un `SET` de sesión quedaría en la conexión del pool y lo heredaría el siguiente request: por eso `app.tenant_id` se fija en un solo lugar, `platform/db`. **Cómo se verifica:** `TestInTenant_TenantDiesWithTheTransaction` y `grep -rn "app.tenant_id" internal --include='*.go' | grep -v platform/` vacío.

## 2. Tabla nueva

```sql
CREATE TABLE sales (
  tenant_id uuid NOT NULL REFERENCES tenants (id),
  id uuid NOT NULL,
  register_id uuid NOT NULL,
  total bigint NOT NULL CHECK (total >= 0),
  currency text NOT NULL,
  PRIMARY KEY (tenant_id, id),
  FOREIGN KEY (tenant_id, register_id) REFERENCES registers (tenant_id, id)
);
ALTER TABLE sales ENABLE ROW LEVEL SECURITY;
ALTER TABLE sales FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON sales
  USING (tenant_id = nullif(current_setting('app.tenant_id', true), '')::uuid)
  WITH CHECK (tenant_id = nullif(current_setting('app.tenant_id', true), '')::uuid);
```

- `current_setting(..., true)` sin tenant da `NULL` o `''`; `nullif` los iguala y la comparación con `NULL` no devuelve filas. Falla cerrado.
- `FORCE` sujeta también al dueño de la tabla. Sin él, el rol migrator ve todo.
- Una sola política permisiva por tabla: Postgres las combina con **OR**, así que una segunda con `USING (true)` abre la tabla entera. Para restringir más, `AS RESTRICTIVE`.

## 3. Lo que RLS no cubre solo

RLS filtra filas, pero hay caminos que lo esquivan. `migrate.VerifyTenancy` lee el catálogo **antes del commit de cada migración** y la rechaza si encuentra alguno:

| Fuga | Por qué pasa | Regla |
|---|---|---|
| Tabla sin `tenant_id` | Nadie notó que faltaba | `tenant_id`, o declararla global |
| Partición sin RLS | No lo hereda si se consulta directo | RLS también en cada partición |
| Política sin `app.tenant_id` | Se suma con OR a la buena | Filtrar por el tenant |
| Clave foránea sin `tenant_id` | Postgres valida las claves **sin** aplicar RLS: un tenant puede apuntar a una fila de otro y saber que existe | `FOREIGN KEY (tenant_id, x_id) REFERENCES xs (tenant_id, id)` |
| Índice único sin `tenant_id` | El error `23505` revela que otro tenant ya usa ese valor | `UNIQUE (tenant_id, code)` |
| Vista normal | Lee con los permisos de su dueño | `WITH (security_invoker = true)` |
| Vista materializada | No admite RLS | Tabla con `tenant_id` mantenida por un job |
| `SECURITY DEFINER` | Corre como su dueño | Evitarla, o declararla |

**Excepciones:** se declaran en la base, en la misma migración, y el porqué es obligatorio:

```sql
COMMENT ON TABLE plans IS 'tenant: global — catálogo de planes, igual para todos';
COMMENT ON INDEX payments_external_id IS 'tenant: global — el ID lo asigna Mercado Pago y es único en su sistema';
```

El `code-reviewer` lee cada comentario `tenant: global` nuevo como un hallazgo que hay que justificar. **Cómo se verifica:** `TestRun_RejectsLeaks`, un caso por fila de la tabla.

## 4. Caminos sin JWT

| Camino | Cómo entra el tenant |
|---|---|
| Webhook (Mercado Pago, WhatsApp) | Se valida la firma; se busca el tenant en una tabla global que solo tiene `external_account_id → tenant_id`, con `InGlobal`; después todo va en `InTenant`. El tenant nunca se lee del cuerpo |
| Cola | El mensaje lleva `tenant_id`, escrito por el propio backend; un mensaje es de un solo tenant |
| Job programado | Lista los tenants activos con `InGlobal` y abre un `InTenant` por cada uno. El error de un tenant se registra y no frena a los demás |
| Usuario con varios tenants (padre con hijos en dos colegios) | El token lleva **un** tenant activo. Cambiar de tenant es pedir otro token |
| Soporte o reportes entre tenants | No se hace con el rol de la API. Se decide en un ADR |
| S3, caché, logs | Prefijo o clave con el tenant; en logs va el `tenant_id`, nunca datos personales |

RLS separa tenants, no personas: que un padre vea solo a sus hijos es autorización de `application`, con su propio test.

## 5. Tests obligatorios por repositorio

Contra Postgres real y con el rol de la API (`dbtest.New(t, ms).App`):

```go
func TestSales_IsolatesTenants(t *testing.T) {
	repo := postgres.NewSales(dbtest.New(t, migrations(t)).App)
	a, b := newTenant(t), newTenant(t)
	id := seedSale(t, repo, a)

	_, err := repo.Get(t.Context(), b, id)
	require.ErrorIs(t, err, application.ErrSaleNotFound)
	require.ErrorIs(t, repo.Void(t.Context(), b, id), application.ErrSaleNotFound)

	_, err = repo.Get(t.Context(), a, id)
	require.NoError(t, err)
}
```

La plantilla `db/` ya prueba una vez por módulo que RLS aísla **sin** `WHERE`, que rechaza insertar para otro tenant y que el tenant no sobrevive a la transacción.

## 6. Síntomas

| Síntoma | Causa | Arreglo |
|---|---|---|
| `new row violates row-level security policy` | El tenant de la fila no es el de la transacción | Revisar qué tenant recibió `InTenant` |
| Cero filas con datos presentes | Se consultó sin `InTenant`, o con el rol migrator | Está funcionando: envolver el acceso |
| `invalid input syntax for type uuid: ""` | Falta `nullif` en la política | Usar la política de §2 |
| `permission denied for table` en `DELETE` | No se concede por defecto | `GRANT DELETE` en la migración, si corresponde |
| Los tests cross-tenant pasan pero producción filtra | Los tests corren como superusuario | `dbtest` lo impide; no conectarse por fuera de él |

## 7. Checklist

- [ ] ¿Tabla nueva con `tenant_id`, `ENABLE`, `FORCE`, una política con `USING` y `WITH CHECK`, PK y claves foráneas con `tenant_id`?
- [ ] ¿Cada `tenant: global` nuevo tiene un porqué que se sostiene?
- [ ] ¿Commands, puertos y repos reciben `tenant.ID`, y cada query filtra por `tenant_id`?
- [ ] ¿Webhooks, colas y jobs entran con `InTenant`, un tenant por vez?
- [ ] ¿Test cross-tenant de lectura y escritura con el rol de la API?
- [ ] ¿La autorización entre personas del mismo tenant tiene su propio test?
