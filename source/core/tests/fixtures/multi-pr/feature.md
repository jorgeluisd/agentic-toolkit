# 0042-agenda-bloqueos — bloquear un rato en la agenda y verlo
Nivel: full · Rama: feat/agenda-bloqueos · Runner: pnpm test
GATE 2: 4 PR. El PR 1 trae la migración y pide «ok»; los PR 2, 3 y 4 van por GATE 2 auto.

## Exploración
Los bloqueos viven en catalog; la agenda no los muestra. DECISIÓN: sí

## Propuesta
Enfoque A: un PR por capa de valor (datos, atajos, fuera de turno, filtro).

### GATE 2
GATE 2: humano si el diff de un PR trae una migración (regla del proyecto).
- PR 1 trae la migración; los demás no.

## Specs

### PR 1 — datos y API
S1. `POST /blocks` guarda el motivo y el autor del bloqueo.
S2. Un bloqueo se respeta al reservar: «Ese horario está bloqueado».

### PR 2 — atajos
S3. La hoja ofrece «Almuerzo · 13:00–14:00» y «Desde ahora · 30 min».
S4. «Desde ahora» redondea hacia abajo a 15 min en la zona del salón.

### PR 3 — horas fuera de turno
S5. La vista Día sombrea las horas fuera de turno.

### PR 4 — filtro adaptativo
S6. El filtro abre en la última selección.

### Transversal
S9. Toda la copia nueva está en español neutro.

## Diseño
Piezas por capa en catalog y web. AMENAZAS: ninguna con activo real.

### GATE 2: PR 1 humano — trae migración (regla del GATE 1). PR 2, PR 3 y PR 4 auto — disparador: ninguno.

## Tasks

### PR 1 — rama `feat/agenda-bloqueos`
- [x] T1 (S1) · migración · TDD ON · capaz · @SHA1@
- [x] T2 (S2) · api · TDD ON · capaz · @SHA1@
- [x] T7 (S1, S2) · hallazgos medios del review del PR 1 · TDD ON · capaz · @SHA1@

### PR 2 — rama `feat/agenda-atajos`
- [x] T3 (S3, S4) · web · TDD ON · capaz · @SHA2@
- [x] T4 (S9 + cierre) · cierre · TDD OFF · capaz · @SHA2@
- [x] T8 (S4) · hallazgo alto del review del PR 2 · TDD ON · capaz · @SHA2@

### PR 3 — rama `feat/agenda-fuera-de-turno`
- [ ] T5 (S5) · web · TDD ON · capaz

### PR 4 — rama `feat/agenda-filtro`
- [ ] T6 (S6, S9) · web · TDD ON · capaz

## Log
L1 2026-12-07 humano (textual): > quiero bloquear un rato en la agenda y verlo
L2 2026-12-07 orquestador: GATE 1 aprobado; 4 PR.
