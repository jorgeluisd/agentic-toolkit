#!/usr/bin/env bash
# Arma un módulo Go con las plantillas de Postgres, como lo haría un proyecto, y corre
# lint, tests, migraciones y sqlc contra el Postgres de compose.yml.
set -euo pipefail

T="$(cd "$(dirname "$0")/../../source/stack-go/templates" && pwd)"
M="$(mktemp -d)"; cd "$M"
trap 'docker compose down -v >/dev/null 2>&1 || true; rm -rf "$M"' EXIT

mkdir -p internal/{platform,kernel,archtest} cmd db internal/events/adapters/postgres/queries
cp -r "$T"/postgres/{db,migrate} internal/platform/
cp -r "$T"/postgres/cmd/migrate cmd/
cp -r "$T"/postgres/{migrations,bootstrap.sql} db/
cp -r "$T"/kernel/* internal/kernel/
cp "$T"/archtest/tenant_test.go "$T"/archtest/arch_test.go internal/archtest/
cp "$T"/postgres/compose.yml .
cp "$T"/golangci.yml .golangci.yml
grep -rl OWNER/REPO . | xargs sed -i 's#github.com/OWNER/REPO#example.com/shop#g'
sed -i 's/tenantColumn = "coach_id"/tenantColumn = "tenant_id"/' internal/archtest/tenant_test.go

cat > internal/events/adapters/postgres/queries/events.sql <<'SQL'
-- name: ApplyEvent :execrows
INSERT INTO applied_events (tenant_id, client_event_id, applied_at)
SELECT @tenant_id, @client_event_id, @applied_at ON CONFLICT DO NOTHING;

-- name: PendingOutbox :many
SELECT id, topic, payload FROM outbox WHERE tenant_id = @tenant_id AND sent_at IS NULL ORDER BY created_at LIMIT @max_rows;
SQL
cat > sqlc.yaml <<'YAML'
version: "2"
sql:
  - engine: postgresql
    schema: db/migrations
    queries: internal/events/adapters/postgres/queries
    gen:
      go:
        package: gen
        out: internal/events/adapters/postgres/gen
        sql_package: pgx/v5
        emit_empty_slices: true
YAML

go mod init example.com/shop
go get github.com/jackc/pgx/v5@v5.13.0 github.com/stretchr/testify@v1.12.1
go run github.com/sqlc-dev/sqlc/cmd/sqlc@v1.31.1 generate
go mod tidy

echo "== formato, vet y lint"
test -z "$(gofmt -l internal cmd)" || { gofmt -d internal cmd; exit 1; }
go vet -tags integration ./...
go run github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.16.0 run

echo "== base local con los roles de RDS"
docker compose up -d --wait
export DATABASE_URL='postgres://app_api@127.0.0.1:5432/app?sslmode=disable'
export MIGRATE_DATABASE_URL='postgres://app_migrator@127.0.0.1:5432/app?sslmode=disable'
go run ./cmd/migrate
go run ./cmd/migrate 2>&1 | tee second.log
grep -q '0 aplicadas' second.log

echo "== tests"
go test -race -count=1 -tags integration ./...
