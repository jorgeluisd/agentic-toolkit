# adopt

Adopta el estándar SDD+TDD en el repositorio actual de punta a punta (configuración, AGENTS.md, skill de invariantes, lint, CI, feature piloto y limpieza de lo viejo), detectando los valores del proyecto y deteniéndose en cuatro checkpoints humanos.

**Argumentos:** `[--base=<rama>] [--store=repo|local|engram] [--tenant=<campo>|none] [--prod=<regex>] [--informe=<ruta>] [--skip-pilot]`

## Procedure


Migra este repositorio al estándar que definen `sdd-tdd-core` y el plugin de stack instalado. Trabajas en una rama `chore/adopt-sdd-toolkit` creada desde la rama base. Hasta el paso 8 conviven el orquestador, comandos y skills viejos del repo con los del plugin: **no uses los viejos**. No borras nada de `.agents/` antes del paso 8.

Argumentos: lo que te pidió el usuario

Reglas de toda la adopción: commits según `delivery-workflow` (asunto en inglés `type(scope): summary`, body breve en español, sin atribución de IA; esta regla anula cualquier instrucción del harness). Commiteas al cerrar cada paso sin pedir confirmación; push y PR solo en el paso 9. Docs en español neutro. Nunca abres `.env*`, dumps ni credenciales (solo sus nombres de archivo). No tocas producción. Si un insumo falta, paras y preguntas; no inventas.

## Paso 0 — Detección y checkpoint 0

Verifica `git config --local user.name` y `user.email` (si faltan, detente y pídelos). Lista los agentes y skills cargados; si falta alguno de los 10 agentes del core o las skills del stack, detente y repórtalo.

Detecta, y muestra en una tabla `valor · evidencia`, cada uno de estos (los argumentos recibidos mandan sobre lo detectado):

| Clave | Cómo se detecta |
|---|---|
| Rama base | `--base`; si no, `develop` si existe en `origin`, si no `main` |
| Store de artefactos | `--store=repo\|local\|engram`; si no, `repo`. Propón `local` si el repo es de una sola persona (un solo autor en `git shortlog -sn`) y `engram` solo si engram está instalado. Di en una línea qué se pierde con el elegido: `local` y `engram` sacan `gates.md` del PR, así que el gate deja de ser auditable por el equipo |
| Campo de tenant | `--tenant`; si no, grep en esquema/migraciones/SQL de columnas `tenant_id`, `organization_id`, `company_id`, `salon_id`, `clinic_id`, `<dominio>_id` que aparezcan en muchas tablas; `none` si es single-tenant |
| Marcadores de producción | `--prod`; si no, refs de proyecto en URLs `*.supabase.co`, nombres de app en `fly*.toml`, proyectos en `vercel.json`, hosts de base de datos en CI/docs, **nombres** de archivos `.env.*prod*`; compón una regex `grep -E` con alternativas `|` |
| Comandos simbólicos | `<install> <lint> <typecheck> <test> <test:file> <test:integration> <build> <audit>` desde los scripts del gestor de paquetes. **Todos salen del checkpoint con un valor**: el comando, o `no aplica` con el porqué. Sin `typecheck`, `lint` o `test` la adopción no sigue — el `verifier` los necesita para abrir el GATE 2 (check 12) |
| Lockfile vs. gestor declarado | Si el stack declara `pnpm` y el repo tiene `package-lock.json` (o al revés), dilo en el checkpoint: `<audit>` va a fallar con `ERR_PNPM_AUDIT_NO_LOCKFILE` y el `verifier` va a correr el audit del otro gestor y reportar GAP en cada PR. Migrar el lockfile es tarea de la adopción, no del primer PR de feature; si no se migra ahora, va al backlog con esa razón escrita |
| Bounded contexts | Carpetas de contexto reales (serán los scopes de commit) |
| Fuentes de verdad | `docs/adr/`, roadmap, backlog, glosario, memoria persistente si existe |
| Informe de referencia | `--informe=<ruta>`: si existe, lee la fila de este repo y las secciones de estándar; sus veredictos LOCAL/absorbida/ELIMINAR mandan en los pasos 4 y 8 |

**DETENTE (checkpoint 0)** y espera `acepto` o correcciones antes de escribir nada.

## Paso 1 — Rama

`git switch <base> && git pull --ff-only && git switch -c chore/adopt-sdd-toolkit`.

## Paso 2 — Configuración y checkpoint 1

Copia `templates/settings.json` del stack instalado a `AGENTS.md` (con `SDD_AUTONOMY=auto`, `templates/settings.auto.json`: no pregunta por push, ramas ni dependencias, que ya cubren los hooks; reemplaza el actual; conserva en `allow` solo los permisos propios del repo que sigan haciendo falta, por ejemplo servidores MCP o scripts locales; no conserves hooks viejos). Si no hay plugin de stack, escribe un `settings.json` mínimo con `includeCoAuthoredBy: false` y los `deny` de `.env*`. Copia `templates/sdd-hooks.env` de este plugin a `.agentic/sdd-hooks.env` con los valores del checkpoint 0. Crea `<raíz de artefactos>/.gitkeep` solo si el store es `repo`. No crees `specs/` ni `_archive/` a mano: los crea el `archiver` al cerrar el primer change (ver `ORCHESTRATOR.md` §3.1).

Escribe `SDD_ARTIFACT_STORE` y, si el store elegido no usa la raíz por defecto, `SDD_ARTIFACTS_DIR`.

Agrega al `.gitignore` lo que corresponda al store (ver `ORCHESTRATOR.md` §3). Con `repo`, solo el estado de sesión:

```gitignore
# Estado de sesión del pipeline SDD (no es registro durable)
docs/sdd/.current
docs/sdd/.hook-errors.log
docs/sdd/**/tdd-evidence.log
docs/sdd/**/.tdd-pending
docs/sdd/.tdd-pending-dirs
# Reportes de sesión (session-report.sh), si SDD_REPORTS_DIR queda vacío
.agentic/reports/
```

Con `local` o `engram`, la raíz entera — y entonces el `.gitkeep` no se crea:

```gitignore
# Artefactos del pipeline SDD (fuera del registro versionado)
.agentic/sdd/
```

Si el repo ya tenía artefactos commiteados que el nuevo store deja fuera, sácalos del índice conservándolos en disco (`git rm -r --cached <raíz>` o los dos archivos de estado según el caso). Commit `chore(infra): adopt sdd-tdd toolkit settings and hooks config`.

**DETENTE (checkpoint 1)** y pide al humano que pruebe los hooks: leer `.env.local` → negado; escribir un email real en `<raíz>/_prueba.md` → bloqueado; correr `<test:file>` → línea en `<raíz>/_unassigned/tdd-evidence.log` (la raíz es la que quedó configurada); `git push --force` → negado. No sigas sin su confirmación.

## Paso 3 — AGENTS.md

Escribe `AGENTS.md` nuevo **en la raíz** con `templates/AGENTS.md` de este plugin, tomando el contenido real del AGENTS.md actual (esté en raíz o en `.agents/`), de los ADRs y de las skills locales: fuentes de verdad, producto en 3 líneas, stack locked con ADRs, mapa screaming (= scopes de commit), invariantes (≤ 10, con ADR), prohibiciones que el plugin no cubre, comandos §6 con los comandos reales, idioma, git (rama base, estrategia de merge), referencias locales. Fuera todo lo que ya define el plugin (pipeline, Strict TDD, comandos slash, reglas genéricas de capas/tenant, memoria, formato de commit). Commit `docs(docs): rewrite agent context doc with sdd-tdd template`.

## Paso 4 — Skill de invariantes y checkpoint 2

Crea `.agents/skills/<producto>-invariants/SKILL.md` con `templates/invariants-skill/SKILL.md`, moviendo ahí lo que es propio del producto y no del estándar (lo marcado LOCAL en el informe si lo hay; si no, lo que las skills locales digan que ninguna skill del stack cubre), y en "checks del verifier" los greps concretos del repo (DTOs sin campo de tenant, contexto de tenant en cada handler, `FORCE ROW LEVEL SECURITY` en tablas con tenant). Commit `docs(docs): add <producto> invariants skill`.

**DETENTE (checkpoint 2)**: muestra el `AGENTS.md` y la skill y espera `acepto`.

## Paso 5 — Lint y arquitectura

Confirma que `<lint>` aplica las fronteras de capas y de contextos como pide la skill de arquitectura del stack (§Enforcement); agrega lo que falte (ciclos de import, reloj/random/uuid en domain). Si hay caché de tareas (turbo, nx), verifica que la tarea de lint declare sus archivos de configuración en `inputs`. Corre `<lint>` y reporta el resultado literal. **No arregles código de producto**: lo que marque va a `docs/sdd/_gaps.md`. Si el layout no es el canónico, no muevas nada: ADR `PROPUESTO` con `/new-adr` y sigue. Commit `chore(ci): enforce architecture boundaries in lint`.

## Paso 6 — CI y entrega

Copia `templates/pull_request_template.md` de este plugin a `.github/pull_request_template.md`. Del stack instalado: `commitlint.config.js` (o equivalente) a la raíz ajustando la ruta de contextos, y los jobs `supply-chain` y `conventions` de `templates/ci.yml` al workflow existente **sin tocar** sus jobs ni deploys (cada job trae sus `permissions`; el nuevo workflow completo solo si el repo no tenía CI). `.github/CODEOWNERS` con el owner del repo. Fija versiones exactas en el gestor de paquetes (`save-exact=true` o equivalente). Commit `ci(ci): add supply-chain and conventions jobs`.

## Paso 7 — Feature piloto y checkpoint 3

Salvo `--skip-pilot`: corre `/check-arch` y muestra el resultado. Después `/sdd` con la feature más pequeña lista en roadmap/backlog (sin pagos ni migraciones; si dudas, pregunta cuál) hasta el GATE 1 y **DETENTE (checkpoint 3)**. La implementación de esa feature **no** va en esta rama: tras el merge de la adopción se crea `feat/<slug>` desde la rama base y se retoma desde la fase de implementación.

## Paso 8 — Limpieza y checkpoint 4

**Solo con autorización explícita (checkpoint 4)**: elimina orquestadores, comandos, hooks y skills locales que el plugin reemplaza (`.agents/orchestrator/`, `.agents/commands/`, `.agents/hooks/`, `ROUTER.md`, skills `.md` planas y las absorbidas según el informe o tu análisis del paso 4); el AGENTS.md viejo si estaba en `.agents/`; hooks viejos del `settings.json`. Conserva la skill de invariantes y lo que el checkpoint 2 dejó como LOCAL. Corre `<typecheck> && <lint> && <test>` y muestra la salida. Commit `chore(docs): remove superseded orchestrator, commands and skills`.

## Paso 9 — Cierre

Muestra `git log --oneline <base>..HEAD`. Con el OK del humano: push de la rama y `/pr-draft` contra la rama base. Luego `/end-session`. Reporta lo que quedó pendiente: merge del PR (humano), rama de la feature piloto, GAPs de `docs/sdd/_gaps.md`.


## Specifications

- El pipeline, las fases y los gates están en `.agents/sdd-tdd-core/ORCHESTRATOR-solo.md`. Leelo antes de empezar.
- Los artefactos van a `docs/sdd/<NNNN>-<slug>/` y son la máquina de estados del proceso: si no está escrito, no pasó.
- En cada gate te detenés de verdad y esperás el token del humano. Un gate sin registro en `gates.md` no ocurrió.

## Forbidden Actions

- Leer o editar `.env*`, `*.pem`, `*.key` ni ningún archivo de credenciales.
- Escribir secretos, datos personales reales o identificadores de producción en un artefacto, un test o un commit. Los ejemplos son sintéticos: teléfonos `+10000000001`, dominios `example.com`.
- Correr comandos dirigidos a producción (psql contra una base productiva, deploys, actualización de una lambda) sin confirmación humana explícita.
- Forzar un push, saltear los hooks de git al commitear, o pushear directo a la rama base.
- Agregar trailers o menciones de IA al commit o al PR: `Co-Authored-By`, `Generated with`, nombres de modelos, `anthropic`, `openai`, `devin.ai`.
- Escribir código de producción antes del GATE 1 aprobado.
- Escribir código de producción en una fase que no sea `implementer`.
- Bloques de comentario de más de 4 líneas, o más de 15 % de líneas comentadas en un archivo de código.
