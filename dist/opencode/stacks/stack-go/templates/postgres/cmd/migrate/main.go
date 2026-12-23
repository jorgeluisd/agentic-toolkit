package main

import (
	"context"
	"log"
	"os"

	"github.com/jackc/pgx/v5"

	"github.com/OWNER/REPO/internal/platform/migrate"
)

func main() {
	ms, err := migrate.Load(os.DirFS("db"), "migrations")
	if err != nil {
		log.Fatalf("migrate: %v", err)
	}
	ctx := context.Background()
	conn, err := pgx.Connect(ctx, os.Getenv("MIGRATE_DATABASE_URL"))
	if err != nil {
		log.Fatalf("migrate: conectar: %v", err)
	}
	defer func() { _ = conn.Close(ctx) }()
	n, err := migrate.Run(ctx, conn, ms)
	if err != nil {
		log.Fatalf("migrate: %v", err) //nolint:gocritic // el proceso termina y cierra la conexión
	}
	log.Printf("migrate: %d aplicadas", n) //nolint:gosec // G706: n es un conteo, no texto de afuera
}
