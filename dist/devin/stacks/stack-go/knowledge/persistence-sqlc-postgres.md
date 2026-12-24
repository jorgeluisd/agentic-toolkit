# persistence-sqlc-postgres

**Cuándo aplica (trigger de la entrada de Knowledge):** Solo proyectos Go sobre Postgres (RDS), no Aurora DSQL. sqlc + pgx v5, migraciones propias con una transacción por archivo, checksum y verificación de aislamiento antes del commit, roles api y migrator por producto sin BYPASSRLS, varias bases en una instancia compartida, presupuesto de conexiones desde Lambda, TLS con la CA de RDS, Repeatable Read con reintento, idempotencia por client_event_id, ledger y Postgres local con los mismos roles. Usar cuando se crea o cambia una tabla, migración, query de sqlc, repositorio, rol o la conexión.

---

# Persistencia: sqlc + pgx sobre Postgres

**Cuál skill aplica:** esta si la base es Postgres (RDS); `persistence-sqlc-dsql` si es Aurora DSQL. Nunca las dos. La base se decide en un ADR y se escribe en el documento de contexto del proyecto. El aislamiento por tenant está en `multi-tenancy-postgres-rls`.

Plantillas: `templates/postgres/` (`db/`, `migrate/`, `cmd/migrate/`, `migrations/`, `bootstrap.sql`, `compose.yml`). Reemplazan a las del mismo nombre en `templates/`, que son para DSQL.

## 1. Bases y roles

Una instancia puede alojar varios productos: **una base por producto**, sin consultas entre bases. `bootstrap.sql` crea, para el producto `comercio`:

| Rol | Quién lo usa | Puede |
|---|---|---|
| `comercio_api` | Las Lambdas: API, webhooks, workers y jobs | `SELECT`, `INSERT`, `UPDATE`; `DELETE` solo donde una migración lo concede. Sujeto a RLS |
| `comercio_migrator` | Solo `cmd/migrate` | Dueño de la base y las tablas. También sujeto a RLS, por `FORCE` |

- **Ningún rol tiene `BYPASSRLS` ni es superusuario.** El usuario maestro de RDS solo corre `bootstrap.sql`, a mano, una vez por producto e instancia.
- Un rol por producto, porque los roles son de toda la instancia. `REVOKE ALL ... FROM PUBLIC` impide que el rol de otro producto se conecte a esta base.
- Las contraseñas se ponen con `\password` y se guardan en SSM (`SecureString`). No aparecen en archivos ni en comandos.
- Una tabla que solo crece (movimientos, auditoría) quita el permiso en su migración: `REVOKE UPDATE ON ledger_entries FROM comercio_api`.

**Cómo se verifica:** `TestRun_APICannotTouchTheVersionTableNorDeleteByDefault`; `dbtest` se niega a correr con un rol que salte RLS.

## 2. Conexiones desde Lambda

El límite es de la instancia y se reparte entre todos los productos que viven en ella.

- `CONNECTION LIMIT` por rol en `bootstrap.sql`: un producto no puede dejar sin conexiones a otro.
- Concurrencia reservada de todas las Lambdas del producto ≤ `CONNECTION LIMIT` del rol. Cada instancia de Lambda usa una conexión; `MaxConns = 2` es margen, no presupuesto. Se comprueba con un test del CDK que suma las concurrencias.
- Al agotarse, Postgres responde `53300`: el adapter devuelve `KindUnavailable` (`BUSY`, 503) y el cliente reintenta.
- `idle_session_timeout` libera las conexiones de Lambdas congeladas; pgx detecta la conexión cortada y abre otra.
- `NewPool` no conecta en el init. TLS verifica la CA y el nombre del servidor: el bundle regional de RDS se versiona en `internal/platform/db/rds-ca.pem` y entra con `//go:embed`.
- **Nunca** se usa el pool dentro de una transacción abierta: se usa `tx`. Lo contrario gasta otra conexión, sale del tenant y puede bloquearse a sí mismo.

## 3. Transacciones

| Función | Para |
|---|---|
| `db.InTenant(ctx, pool, t, fn)` | Todo caso de uso que escribe |
| `db.ReadTenant(ctx, pool, t, fn)` | Consultas; una escritura adentro falla |
| `db.InGlobal(ctx, pool, fn)` | Solo tablas globales declaradas |

- Repeatable Read fijo. Dos escrituras sobre la misma fila no se pisan: la segunda falla con `40001` y se reintenta (también `40P01`, deadlock), hasta 5 veces. Por eso `fn` **relee, muta y escribe** adentro, sin efectos afuera (skill `application-cqrs` §3).
- Repeatable Read **no** ve el conflicto cuando dos transacciones leen lo mismo y escriben filas distintas (dos consumos que por separado respetan el tope diario y juntos no). Ese caso bloquea una fila común antes de leer: `SELECT ... FROM accounts WHERE tenant_id = @tenant_id AND id = @id FOR UPDATE`, y además la modifica o lleva un `CHECK`. **Cómo se verifica:** test de integración con dos escrituras simultáneas que juntas romperían la regla.
- Dinero: `bigint` en unidad menor más `currency`. El saldo es una fila con `CHECK (balance >= 0)` o con el tope que corresponda, y se actualiza en la misma transacción que inserta el movimiento.

## 4. Migraciones

- `db/migrations/NNNN_slug.sql`. Cada archivo corre en **una transacción junto con su registro**: o queda todo o no queda nada. Puede tener varias sentencias; tabla, RLS, política e índices van juntos.
- Antes de cada commit corre `VerifyTenancy`: una tabla sin aislamiento hace fallar la migración y no llega a existir (`multi-tenancy-postgres-rls` §3).
- El runner guarda un checksum: editar una migración aplicada la hace fallar. Se corrige con una nueva.
- Aditivas (expand/contract): columna nullable → backfill → `NOT NULL` en una migración posterior. En tablas con datos, `NOT NULL` y claves foráneas se agregan con `NOT VALID` y se validan aparte.
- Índice en una tabla con datos: archivo propio con la línea `-- migrate: no-transaction` y `CREATE INDEX CONCURRENTLY`. Si se corta, queda un índice `INVALID`: se borra y se repite.
- `lock_timeout` de 5 segundos: una migración que no consigue el bloqueo falla en vez de frenar las ventas.
- **Backfill entre tenants:** el migrator también está sujeto a RLS y ve cero filas. En la misma transacción: `ALTER TABLE x NO FORCE ROW LEVEL SECURITY`, el `UPDATE`, y otra vez `FORCE`. Si se olvida el `FORCE`, `VerifyTenancy` rechaza la migración. Bloquea la tabla mientras dura: para tablas grandes, un job por tenant.
- Las corre `cmd/migrate` con `MIGRATE_DATABASE_URL`, nunca el init de la Lambda.

**Cómo se verifica:** `TestRun_AppliesOnceAndDetectsEditedMigrations`; en CI se corre `cmd/migrate` dos veces y la segunda aplica cero.

## 5. Esquema

- Tablas en plural `snake_case`; `tenant_id uuid NOT NULL` y PK `(tenant_id, id)`; todo índice empieza por `tenant_id`.
- IDs UUID v7 generados por la app: el cliente sin conexión crea IDs sin red.
- `timestamptz` siempre; estados en `text` con `CHECK`; `NOT NULL` por defecto.
- Sin triggers ni lógica en PL/pgSQL aunque Postgres los permita: la lógica vive en Go y se prueba ahí.

## 6. Idempotencia y outbox

`migrations/0001_platform.sql` trae `tenants`, `applied_events` y `outbox`.

- `INSERT INTO applied_events ... ON CONFLICT DO NOTHING` dentro de `InTenant`. Cero filas insertadas = el evento ya se aplicó: no se ejecuta el cambio y se devuelve `replay = true`. **Cómo se verifica:** test que aplica el mismo `client_event_id` dos veces, en secuencia y a la vez, y cuenta un solo efecto.
- El aviso o la factura se inserta en `outbox` en la misma transacción que el cambio. Un job recorre los tenants, envía a la cola y marca `sent_at`. La entrega es al menos una vez: quien consume también es idempotente.

## 7. sqlc

```yaml
# sqlc.yaml
version: "2"
sql:
  - engine: postgresql
    schema: db/migrations
    queries: internal/sales/adapters/postgres/queries
    gen:
      go:
        package: gen
        out: internal/sales/adapters/postgres/gen
        sql_package: pgx/v5
        emit_empty_slices: true
```

- sqlc lee las migraciones directamente: no hace falta `db/schema.sql`.
- Un bloque `sql:` por contexto. `gen/` se commitea, no se edita, y el CI falla si no coincide.
- El repositorio envuelve `gen.New(tx)`: traduce filas con `Rehydrate` y errores (`pgx.ErrNoRows` → `ErrNotFound`, `23505` → conflicto del caso de uso, `23514` → regla de dominio). `gen` nunca sale del adapter.

## 8. Local y CI

`compose.yml` levanta Postgres con `bootstrap.sql`, o sea con los mismos dos roles que RDS. La versión mayor de la imagen es la de la instancia real.

```bash
export DATABASE_URL='postgres://app_api@127.0.0.1:5432/app?sslmode=disable'
export MIGRATE_DATABASE_URL='postgres://app_migrator@127.0.0.1:5432/app?sslmode=disable'
```

Cambios sobre `templates/ci.yml`, que es para DSQL:

1. Job `integration`: las dos variables de arriba, y `go run ./cmd/migrate && go run ./cmd/migrate` sin `-local`.
2. Job `contract`: se quita el paso «Esquema para sqlc».

`dbtest.New(t, ms)` crea un schema por test, lo migra con el rol migrator y devuelve `App` (el pool que usa el código) y `Owner` (para sembrar o inspeccionar). Ver `testing-conventions` §5.

## 9. Checklist

- [ ] ¿La migración trae tabla, RLS, política e índices en el mismo archivo, y es aditiva?
- [ ] ¿Índice sobre tabla con datos en archivo propio, `CONCURRENTLY` y `no-transaction`?
- [ ] ¿Toda consulta va en `InTenant` o `ReadTenant`, y ninguna usa el pool dentro de una transacción?
- [ ] ¿Las reglas que suman varias filas (topes, stock) bloquean una fila común, con test concurrente?
- [ ] ¿`DELETE` concedido solo donde hace falta, y sin `UPDATE` en tablas que solo crecen?
- [ ] ¿La concurrencia reservada cabe en el `CONNECTION LIMIT` del rol?
- [ ] ¿Eventos del cliente registrados en `applied_events` y avisos en `outbox`, en la misma transacción?
