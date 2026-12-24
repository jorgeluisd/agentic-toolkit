-- Plantilla de stack-go para Postgres: copiar a db/bootstrap.sql. Crea la base y
-- los roles de un producto. La corre un humano una vez por instancia, con el
-- usuario maestro; en local la corre compose.yml. No lleva contraseñas:
--   psql "$ADMIN_URL" -v product=comercio -v api_connections=20 -f db/bootstrap.sql
--   y después, en psql:  \password comercio_api   y   \password comercio_migrator
\set ON_ERROR_STOP on
\if :{?product}
\else
  \set product app
\endif
\if :{?api_connections}
\else
  \set api_connections 20
\endif
\set api :product _api
\set migrator :product _migrator

SELECT format('CREATE ROLE %I LOGIN NOCREATEDB NOCREATEROLE CONNECTION LIMIT %s', :'api', :'api_connections')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'api') \gexec
SELECT format('CREATE ROLE %I LOGIN NOCREATEDB NOCREATEROLE CONNECTION LIMIT 3', :'migrator')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'migrator') \gexec

-- El maestro de RDS no es superusuario: para ceder la base tiene que ser miembro del rol.
GRANT :"migrator" TO CURRENT_USER;
SELECT format('CREATE DATABASE %I OWNER %I', :'product', :'migrator')
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'product') \gexec

REVOKE ALL ON DATABASE :"product" FROM PUBLIC;
GRANT CONNECT ON DATABASE :"product" TO :"api";
ALTER ROLE :"api" IN DATABASE :"product" SET statement_timeout = '10s';
ALTER ROLE :"api" IN DATABASE :"product" SET idle_in_transaction_session_timeout = '15s';
ALTER ROLE :"api" IN DATABASE :"product" SET idle_session_timeout = '10min';

\connect :product
SET ROLE :"migrator";
GRANT USAGE ON SCHEMA public TO :"api";
-- DELETE se concede tabla por tabla, en la migración que lo necesita.
ALTER DEFAULT PRIVILEGES GRANT SELECT, INSERT, UPDATE ON TABLES TO :"api";
ALTER DEFAULT PRIVILEGES GRANT USAGE ON SEQUENCES TO :"api";
ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
