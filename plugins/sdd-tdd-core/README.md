# sdd-tdd-core

Proceso de desarrollo guiado por especificación con Strict TDD, **agnóstico de lenguaje**. Aporta 10 agentes, 2 gates humanos, un protocolo de artefactos en disco, comandos de sesión, tres skills de proceso y guardrails por hooks.

Este plugin define **cómo se trabaja**. Las reglas técnicas del lenguaje (capas, dominio, persistencia, tests, seguridad) las aporta un plugin de stack instalado junto a este — `stack-typescript`, `stack-go` u otro. El contexto de negocio y las invariantes viven en el `CLAUDE.md` y en la skill local de invariantes de cada proyecto.

> El proceso completo está especificado en **[`ORCHESTRATOR.md`](ORCHESTRATOR.md)**. Este README es la referencia de instalación, configuración e inventario.

---

## Instalación

```bash
claude plugin marketplace add jorgeluisd/agentic-toolkit
claude plugin install sdd-tdd-core@agentic-toolkit
```

Requiere `bash`, `git` y [`jq`](https://jqlang.github.io/jq/) en el `PATH`: los hooks son scripts de shell que parsean el JSON del harness con `jq`.

---

## Configuración

Los valores que el plugin no puede adivinar, resueltos en este orden:

```
.agentic/sdd-hooks.env del proyecto   →   userConfig del plugin   →   default
        (manda)                              (fallback)
```

El archivo del proyecto se versiona y es la fuente de verdad para ese repo. El `userConfig` existe para instalaciones a nivel de usuario compartidas por varios repos. Plantilla en [`templates/sdd-hooks.env`](templates/sdd-hooks.env).

**Qué repositorio es "el proyecto".** No la raíz de la sesión: la sesión puede abrirse en una carpeta que contiene varios repositorios, y ahí no hay configuración que cargar. Cada hook se ancla en lo que la herramienta está tocando y sube hasta el primer directorio con `.agentic/sdd-hooks.env` y, si no hay ninguno, con `.git` (worktrees y submódulos resuelven a su propia raíz). Las anclas, por orden: el `file_path` del Write/Edit; el directorio que el comando **declara** (`cd <repo> && …`, `pnpm --dir <repo>`, `pnpm -C <repo>`, `npm --prefix <repo>`, `git -C <repo>`), que vale aunque caiga fuera del árbol de la sesión porque es intención explícita; la primera ruta absoluta del comando —heurística, esa sí solo dentro del árbol de la sesión—; el `cwd` del payload; y, al final, la raíz de la sesión. Así la configuración que se carga y la evidencia que se escribe son siempre las del repositorio del cambio, no las del repositorio donde quedó abierta la sesión.

Cuando el repositorio resuelto no es el de la sesión, la línea de evidencia lo dice (`WARN=repo-cruzado`) y, si ese repositorio no tiene feature activa, la corrida va a su propio `_unassigned/` — nunca al log de otro repositorio. El gatekeeper de subagentes resuelve igual: si el prompt del agente nombra rutas de otro repositorio, exige los artefactos **de ese** repositorio y dice a cuál está anclada la sesión, en vez de pedir los de la sesión para un trabajo que no es suyo.

| Clave | `userConfig` | Default | Efecto |
|---|---|---|---|
| `SDD_ARTIFACT_STORE` | `artifact_store` | `repo` | Política del store de artefactos: `repo`, `local` o `engram`. Ver `ORCHESTRATOR.md` §3 |
| `SDD_ARTIFACTS_DIR` | `artifacts_dir` | `docs/sdd` con `repo`, `.agentic/sdd` con el resto | Raíz donde se materializan los archivos. Relativa al proyecto, absoluta o con `~` |
| `SDD_BASE_BRANCH` | `base_branch` | `develop` | Rama base del proyecto. El hook pide confirmación ante push directo a ella, y ante merge/rebase que la involucre |
| `SDD_PROD_MARKERS` | `prod_markers` | vacío | Regex extendida (`grep -E`) que identifica un comando como dirigido a producción. Se suma a los patrones genéricos de deploy y migración |
| `SDD_TENANT_FIELD` | `tenant_field` | vacío | Campo de tenant. Activa los checks de DTOs sin tenant y de RLS en migraciones. Vacío = single-tenant, checks apagados |
| `SDD_TEST_CMD_RE` | `test_cmd_re` | multi-stack | Regex que reconoce una corrida de tests para la evidencia TDD. El default cubre vitest, jest, mocha, tsc, phpunit, pest, artisan test, phpstan, pytest, mypy, go test, cargo test, dotnet test, mvn, gradle, swift test, xcodebuild |
| `SDD_PROGRESS_KEEP_TASKS` | `progress_keep_tasks` | `10` | Tareas cuyo detalle conserva `05-apply-progress.md` antes de rotar. El `implementer` lo relee en cada tarea; pasado el umbral el gatekeeper deniega hasta rotar |
| `SDD_COMMENT_MAX_BLOCK` | `comment_max_block` | `4` | Bloque contiguo máximo de comentario en código fuente |
| `SDD_COMMENT_MAX_PCT` | `comment_max_pct` | `15` | Porcentaje máximo de líneas comentadas por archivo |
| `SDD_LAYOUT` | `layout` | `lite` | `lite`: un solo `feature.md` por feature; `classic`: un archivo por fase. Una feature con artefactos classic sigue en classic. Ver `ORCHESTRATOR.md` §1 |
| `SDD_HANDOFF_MAX_CHARS` | `handoff_max_chars` | `2000` | Tope del prompt con el que se lanza un agente en lite: el handoff es por referencia (ruta + `T#` + `S#`). `0` = sin tope |
| `SDD_HIGH_RISK_PATHS` | `high_risk_paths` | auth, security, payments, billing, webhooks, migrations | Rutas que suben el riesgo del diff a alto: review doble a ciegas y `security-reviewer` obligatorios |
| `SDD_DEPLOY_GUARD` | `deploy_guard` | vacío | `deny`: el agente no despliega ni cambia infraestructura (synth, diff y tests pasan). `ask`: pregunta. Vacío = solo los patrones de producción |
| `SDD_RELEASE_MIN_HOURS` · `SDD_RELEASE_AGE_ALLOW` | — | `72` · vacío | Madurez mínima de toda versión que entra a `pnpm-lock.yaml`, `package-lock.json` o `go.sum` (`hooks/release-age.sh`) y paquetes exentos |

---

## Los agentes

En layout **lite** (default) corren `explorer` → `proposer` (solo si hay una decisión real) → `designer` → GATE 1 → `implementer` → revisores → GATE 2 → `archiver`, todos sobre un solo `feature.md` con secciones fijas (`## Exploración`, `## Propuesta`, `## Specs` con `S#`, `## Diseño`, `## Tasks` con `T#`, `## Log` con el pedido textual en `L1`); `spec-writer` y `task-planner` solo corren en classic. La tabla de abajo es la de classic.

Cada agente corre en su propio contexto y recibe **solo** las referencias de los artefactos previos (`sdd/<change>/<artefacto>`) y su tarea, nunca el historial de chat. El store configurado resuelve cada referencia; ver `ORCHESTRATOR.md` §3.

| # | Agente | Responsabilidad | Artefacto |
|---|---|---|---|
| 1 | `explorer` | Mapa read-only del terreno: qué existe, qué falta, riesgos | `00-explore.md` |
| 2 | `proposer` | 1–3 enfoques con reversibilidad; ADR nace `PROPUESTO` | `01-proposal.md` |
| 3 | `spec-writer` | Criterios G/W/T numerados, bordes, contratos, fuera de alcance | `02-spec.md` |
| 4 | `designer` | Diseño por capa con imports declarados, plan de migración, amenazas | `03-design.md` |
| 5 | `task-planner` | Tareas atómicas con tipo, flag TDD, modelo y criterio de terminado | `04-plan.md` |
| 6 | `implementer` | Único que escribe código de producción; una tarea por vez | `05-apply-progress.md` |
| 7 | `verifier` | Checks mecánicos con salida literal; PASS/FAIL. No corrige | `06-verify.md` |
| 8 | `code-reviewer` | Fidelidad al diseño, reglas de skills, calidad de tests, deuda | `07-review.md` |
| 9 | `security-reviewer` | Lectura adversarial del diff; riesgo residual | `07-security.md` |
| 10 | `archiver` | Post-merge: ADRs, backlog, memoria, próximo paso | `08-close.md` |

El que planifica no implementa; el que implementa no se revisa a sí mismo. `verifier`, `code-reviewer` y `security-reviewer` reciben el diff y los artefactos, nunca el razonamiento del `implementer`.

`strict-tdd` **no es un agente**: es la skill que el `implementer` carga en cada tarea con `TDD: ON`. Separarla en otro subagente rompería el ciclo RED→GREEN a través de una frontera de contexto.

---

## Comandos

| Comando | Argumentos | Qué hace |
|---|---|---|
| `/sdd-tdd-core:sdd` | `<objetivo> [--level=full\|bugfix]` | Ejecuta el pipeline agente por agente, con paradas en los gates |
| `/sdd-tdd-core:adopt` | `[--base=] [--store=] [--tenant=] [--prod=] [--skip-pilot]` | Adopta el estándar en el repo actual: 9 pasos, 4 checkpoints humanos |
| `/sdd-tdd-core:start-session` | `[área]` | Lee el estado local (CLAUDE.md, ADRs, backlog, último cierre) antes de tocar código |
| `/sdd-tdd-core:end-session` | — | Resumen, commits de lo que está en verde, clasificación de hallazgos |
| `/sdd-tdd-core:check-arch` | — | Typecheck + lint + tests + audit; reporta sin corregir |
| `/sdd-tdd-core:audit-status` | `[foco]` | Auditoría read-only del código real contra el plan documentado |
| `/sdd-tdd-core:new-adr` | `[contexto]` | ADR con plantilla canónica, en estado `PROPUESTO` |
| `/sdd-tdd-core:pr-draft` | `[ruta docs/sdd/]` | PR con la única plantilla permitida: Qué cambia · Por qué · Verificación |

---

## Skills

| Skill | Cuándo la carga el agente |
|---|---|
| `sdd-pipeline` | Ante cualquier pedido de implementar, agregar, crear, cambiar, arreglar o migrar código — **aunque no se invoque ningún comando** |
| `strict-tdd` | Al implementar una tarea con TDD ON, o al auditar su evidencia. Protocolo RED-GREEN-TRIANGULATE-REFACTOR de 7 fases |
| `delivery-workflow` | Al commitear, abrir un PR o tocar CI. **Única fuente de verdad** de commits, ramas, PR y CI |

---

## Hooks

Siete scripts en `hooks/`, registrados en [`hooks.json`](hooks/hooks.json). Corren en cada tool call y no dependen de que el agente coopere. Seis más no son hooks sino scripts que corren el orquestador, el verifier o el archiver: `pr-api.sh` (abre y mergea PR por REST; mergea solo hacia la rama base, con GATE 2 y CI en verde), `gate2-auto.sh` (GATE 2 automático atado al sha; en una SDD de varios PR, solo con la sección del PR en curso), `review-plan.sh` (riesgo del diff → cuánta revisión), `release-age.sh` (madurez de las versiones nuevas del lockfile), `session-report.sh` (reporte de sesión en un archivo por día; `--handoff` imprime solo el último Handoff; con carpeta compartida, `--inbox` las consultas entre sesiones y `--since` los bloques nuevos) y `feature-archive.sh` (archiva en `feature-archive-PR<n>.md` lo cerrado de un PR después de su merge).

| Hook | Evento | Qué hace |
|---|---|---|
| `pre-bash.sh` | `PreToolUse` / `Bash` | Guardrails de producción y git antes de ejecutar |
| `pre-github.sh` | `PreToolUse` / herramientas de GitHub (solo Claude Code) | Los mismos guardrails de merge, rama base y deploy cuando el agente no pasa por la terminal |
| `post-bash.sh` | `PostToolUse` + `PostToolUseFailure` / `Bash` | Registra evidencia TDD; verifica identidad y trailers del commit |
| `pre-file.sh` | `PreToolUse` / `Read\|Edit\|Write\|MultiEdit` | Bloquea antes de que nada toque el disco |
| `post-file.sh` | `PostToolUse` / `Edit\|Write\|MultiEdit` | Devuelve el problema al agente para que corrija; avisa (sin bloquear) si un artefacto nombra un sha que no es un commit del repositorio o si se registra un gate sin reporte del día (solo con carpeta de reportes compartida) |
| `pre-task.sh` | `PreToolUse` / `Task` | **Gatekeeper de fases**: deniega el lanzamiento de un agente si le falta un insumo requerido |
| `user-prompt.sh` | `UserPromptSubmit` | Inyecta el recordatorio de clasificar el nivel SDD y, con carpeta de reportes compartida, el aviso de que falta el reporte de hoy. Nunca bloquea |

### Denegado (`deny`)

`git push --force` sin `--force-with-lease` · `--no-verify` · commits con atribución de IA · leer o editar `.env*` · leer, copiar o nombrar almacenes de credenciales del usuario (`~/.ssh`, `~/.aws/credentials` y cachés de sesión, tokens de gh incluso en configs por carpeta, docker, kube, gnupg, gcloud) · `gh auth token` · secretos o datos personales no sintéticos en artefactos, docs, fixtures y tests · filtrar la salida de tests con `| tail`/`| grep` · `npm`/`yarn` en repos con `pnpm-lock.yaml` · aprobación masiva de scripts de instalación · exceso de comentarios · migraciones destructivas, `SET NOT NULL` sin default, tabla con tenant sin `FORCE ROW LEVEL SECURITY`, `SECURITY DEFINER` sin `search_path`, `GRANT` a `anon`/`PUBLIC`.

### Confirmación humana (`ask`)

Comandos que parecen dirigidos a producción · push directo a la rama base (también `HEAD:main` y `refs/heads/main`) · merge, escritura en una rama base o cambio de su protección por la API de GitHub · merge/rebase sobre ramas base · comandos destructivos sobre el árbol o ramas · `git commit -a` · `rm -rf` sobre rutas amplias · lectura de dumps, seeds o archivos de credenciales.

### Evidencia TDD

Cada corrida de tests se registra en `<raíz>/<feature>/tdd-evidence.log`:

```
2026-09-04T01:12:44Z | exit=0 | pnpm test orders | Tests 12 passed (12) Test Files 3 passed | wt=/src/app branch=feat/alta-pedido
2026-09-04T01:14:02Z | exit=1 | pnpm vitest run order.spec.ts | Tests 1 failed (1) Test Files 1 failed (1) | wt=/src/app branch=feat/alta-pedido
2026-09-04T01:16:30Z | exit=0 | pnpm vitest run order.spec.ts && cat > notas.md <<'EOF' … | Tests 1 passed (1) | wt=/src/app branch=feat/alta-pedido | WARN=call-failed-outside-tests
```

`wt=` es el toplevel del worktree donde corrió el comando y `branch=` su rama (`detached@<sha>` sin rama): sirve para auditar de dónde salió cada línea. La feature es la del worktree donde corre el comando —ver [Sesiones en paralelo y worktrees](#sesiones-en-paralelo-y-worktrees)—.

El hook está registrado en `PostToolUse` y en `PostToolUseFailure`: el harness entrega el primero cuando la llamada Bash termina en 0 y el segundo cuando falla, con el exit code y la salida (stdout y stderr mezclados, recortada a unos 10 000 caracteres desde el principio). Así el RED del ciclo —la segunda línea— queda con su código y su resumen reales.

Ninguno de los dos trae el exit code del runner: el payload exitoso no trae ninguno, y el de la llamada fallida es el del comando entero. El hook decide en este orden: el resumen del runner (`N failed` ⇒ rojo; `N passed` sin fallos ⇒ verde), después el evento, y solo si el payload no dice de qué evento viene, una inferencia por palabras. Esa inferencia ya no mira `Error:` ni `ERR_` —los imprime cualquier suite verde que pruebe caminos de error—, y las líneas JSON de log quedan fuera tanto del resumen como de la decisión. El resumen manda sobre el evento porque `<test>; echo $?` sale 0 con los tests en rojo.

Ese exit code es el de la llamada entera, no el de los tests. La tercera línea es una corrida verde encadenada con una escritura que falló por `noclobber`: si el runner reporta tests ejecutados y ninguno rojo, la llamada fallida se registra `exit=0` con `WARN=call-failed-outside-tests`; si no hay rastro del runner, `WARN=no-tests-ran`; si la salida se recortó antes del resumen, `WARN=output-truncated`. Por eso una corrida de tests va sola en su llamada, y toda escritura por heredoc usa `>|` (`cat >| archivo <<'EOF'`), que ignora `noclobber`.

Si no llega ningún evento, queda la marca que `PreToolUse` deja antes de lanzar cada corrida en `<raíz>/<feature>/.tdd-pending/<tool_use_id>`, y se registra como `exit=!0 | … | sin salida capturada | WARN=resultado-inferido-por-ausencia-de-PostToolUse`. `pre-bash` concilia solo las marcas más viejas que el timeout máximo de Bash —una llamada en paralelo puede seguir corriendo— y el `UserPromptSubmit` del turno, todas.

Con secretos y emails redactados por patrón, y estas marcas de sospecha: `WARN=piped-output` si la salida se filtró por un pipe, `WARN=output-truncated` si el harness recortó la salida de una llamada fallida antes del resumen del runner, `WARN=interrupted` si la corrida se cortó, `WARN=no-tests-ran` si el runner salió en verde sin ejecutar un solo test (filtro `-t` mal escrito, todo skipped, "No test files found"), `WARN=backgrounded` si la llamada pasó a background —el evento llega al pasar, no al terminar, y el resultado real no llega nunca: la línea queda `exit=?` y no es ni RED ni GREEN—, `WARN=compile-error` si el rojo es de compilación y ningún caso llegó a ejecutarse (`strict-tdd` §3), y `WARN=full-suite-mid-cycle` si se corrió la suite completa con un RED abierto — la suite es del cierre de tarea y del `verifier`, no del ciclo interno, y cuesta unas 3× más por corrida. El `verifier` contrasta la tabla del apply-progress contra este log.

Este log, `docs/sdd/.current` (el puntero de compatibilidad), `<feature>/.tdd-pending`, `docs/sdd/.tdd-pending-dirs` (el índice de las marcas que quedaron en otro repositorio, que `UserPromptSubmit` consume y borra al cerrar el turno) y `docs/sdd/.hook-errors.log` (donde los hooks anotan un payload que no pudieron leer, en vez de salir en silencio) son **estado de sesión: no se versionan** (`/adopt` los agrega al `.gitignore` del repo). El resto de los artefactos sí — ver `ORCHESTRATOR.md` §3.

### Límites conocidos de los detectores

- **Deploy**: `SDD_DEPLOY_GUARD` reconoce las herramientas por nombre. Un script propio que despliega por dentro no se ve; lo cubren `SDD_PROD_MARKERS` y no dar credenciales.

Los guardrails miran el **código** del comando, no el dato. El cuerpo de un heredoc se escribe en un archivo o se manda por stdin, así que un doc que lista `git commit --no-verify` entre las acciones prohibidas —o una spec que cita un marcador de producción— no dispara nada; la excepción es el heredoc que alimenta a un intérprete de shell (`bash <<'EOF'`), donde el cuerpo sí se ejecuta y se mira entero. La atribución de IA es al revés: ahí el cuerpo del heredoc puede ser el mensaje del commit (`git commit -F - <<'EOF'`), y se mira siempre.

Los guardrails son regex sobre el contenido que el agente va a escribir. Cubren bien lo que reconocen y **no ven nada fuera de eso**. Conviene saber exactamente dónde está el borde antes de confiarles material sensible.

**Secretos** — se aplica a todo archivo salvo `.env.example|sample|template` y el log de evidencia. Reconoce cinco formas:

| Detecta | No detecta |
|---|---|
| `sk-…` (16+ chars) · JWT `eyJ….…` · `postgres://user:pass@…` · `AKIA…` · `-----BEGIN … PRIVATE KEY-----` | Tokens de GitHub (`ghp_`, `gho_`), de Slack (`xox…`), API keys hexadecimales genéricas, bearer sin prefijo `eyJ`, connection strings de MySQL, Mongo o Redis, credenciales en query string |

**Datos personales** — se aplica solo a rutas `docs/`, `fixtures/`, `seeds/`, archivos de test y todo `.md`:

| Detecta | No detecta |
|---|---|
| Emails que no sean `@example.com/org/net`, `@test.local` o `@localhost` · Teléfonos en formato internacional (`+` y 8–15 dígitos) | Nombres y apellidos, direcciones, documentos nacionales (RUT, DNI, CUIT, CPF, NIF), tarjetas, fechas de nacimiento, IPs, **teléfonos en formato local** (`11 5555-5555` no matchea) |

**Corridas de tests** — `SDD_TEST_CMD_RE` reconoce los runners de cada stack y los comandos agregados de gate (`pnpm|npm|yarn|bun|turbo` + `test`, `check`, `verify`, `validate`, `run ci`). `npm ci` queda fuera a propósito: instala dependencias. Un alias propio (`pnpm gate`, `make qa`) no se reconoce sin declarar `SDD_TEST_CMD_RE` en `.agentic/sdd-hooks.env`. El cuerpo de un heredoc no se evalúa: escribir prosa que menciona `vitest` dentro de un `<<EOF` no cuenta como corrida.

Hoy ampliarlos requiere editar `hooks/common.sh` (`SECRET_RE`, `PHONE_RE`) en una copia del plugin: no hay clave de configuración para patrones propios. Si tu proyecto maneja documentos nacionales o teléfonos locales, es el primer lugar donde mirar.

Y hay una categoría que los detectores **no intentan** cubrir, por diseño: `00-explore.md` y `03-design.md` describen tu esquema real, tus endpoints y tus reglas de negocio. Eso no es PII, es propiedad intelectual del producto, y es exactamente para lo que esos artefactos existen. En un repo privado está bien; tenelo presente antes de hacer público un repo que los versiona, porque git es append-only y borrarlos después no los saca del historial.

### Sesiones en paralelo y worktrees

La feature activa es **por worktree**. El puntero vive en el git dir propio de cada worktree, fuera del árbol y sin compartirse:

```bash
git rev-parse --absolute-git-dir          # .git en el principal, .git/worktrees/<nombre> en uno enlazado
cat "$(git rev-parse --absolute-git-dir)/sdd-current"   # 0022-alta-pedido
```

Lo escribe el orquestador al abrir la feature (`/sdd` o el `task-planner`) y lo borra el `archiver`. Antes era un único `<raíz>/.current`: con `docs/sdd/` compartido entre worktrees por symlink, todas las sesiones veían el mismo y las corridas de tests de una sesión de chores quedaban como evidencia de la feature que implementaba otra.

Cómo resuelven los hooks la feature de cada corrida:

1. **El worktree es el del directorio donde corre el comando**, no el de la sesión: el `cd <dir>` que abre el comando (o `--dir`/`-C`/`--prefix`), y si no hay, el `cwd` de la llamada. Se resuelve con `git -C <dir> rev-parse --show-toplevel`, así que `cd ../otro-worktree && pnpm test` anota en la feature de ese worktree.
2. **Se lee `<git dir>/sdd-current` de ese worktree.**
3. **Si no existe**: en el checkout principal se cae a `<raíz>/.current` y, si tampoco está, a `<raíz>/_unassigned/` (como siempre). **En un worktree enlazado no se anota nada**: la corrida no es evidencia de ninguna feature. El gatekeeper de fases tampoco interviene. Con `SDD_HOOKS_DEBUG=1` en el entorno, cada corrida descartada deja una línea `debug:` en `<raíz>/.hook-errors.log`.

Para trabajar con varias sesiones a la vez:

- **Una feature por worktree, una sesión por worktree.** Abrí cada sesión con el cwd en su worktree; la feature se activa desde esa sesión y el puntero queda en ese worktree.
- **Los worktrees de chores u ops no llevan puntero.** Sus corridas de tests no se anotan en ninguna parte, que es lo que corresponde.
- **No escribas `<raíz>/.current` a mano** si hay worktrees en uso: el checkout principal lo sigue leyendo, y cualquier sesión que corra tests ahí anotaría en esa feature. Para activar una feature en un worktree: `printf '%s\n' 0022-alta-pedido > "$(git rev-parse --absolute-git-dir)/sdd-current"`.
- **Para auditar** una línea inesperada, `wt=` y `branch=` dicen de qué worktree y rama salió.

---

### Sesiones en la nube

Para que una sesión de Claude Code en la nube trabaje sola hasta `develop`:

1. **Plugin en la cuenta.** Se agrega en claude.ai. Los marketplaces que declara el `settings.json` de un repo no se cargan en la nube.
2. **Un repo por sesión, fuera de un Project.** Con varios repos, o en un hilo de Project, no se aplican los hooks ni los permisos del repo.
3. **`sdd-hooks.env`** en la rama base:
   ```bash
   SDD_BASE_BRANCH=develop
   SDD_AUTONOMY=auto
   SDD_DEPLOY_GUARD=deny
   SDD_HUMAN_PATHS='^infra/|^\.github/'
   ```
4. **`templates/settings.auto.json`** del stack como `settings.json`. La nube ignora `allow` pero respeta `ask`: con la plantilla normal se detiene en cada `git push`. La sesión se abre en modo automático.
5. **Reglas de rama en GitHub**, que son la barrera real: los hooks leen el texto del comando y un script puede esquivarlos. En `main`, PR obligatorio y aprobación tuya; en `develop`, PR obligatorio y checks requeridos; en las dos, sin force-push ni borrado.
6. **Sin credenciales de AWS** en el entorno.

Antes de dejarla sola, pídele que corra `gh auth token`: si el hook no lo deniega, el plugin no está activo y no hay guardrails.

El **GATE 1 sigue siendo humano** en nivel `full`: la sesión se detiene tras el diseño hasta el `acepto`. Los reportes de sesión y la evidencia TDD viven en la máquina de esa sesión; entre sesiones solo se comparte lo que llega al repo.

## Ciclo de vida de los artefactos

```
<raíz>/
  <NNNN>-<slug>/              change en vuelo
  specs/<capacidad>/spec.md   registro durable, uno por capacidad, in place
  _archive/<fecha>-<slug>/    changes cerrados
```

Al cerrar, el `archiver` reconcilia el `02-spec.md` del change contra el spec de la **capacidad** que toca y mueve la carpeta a `_archive/<YYYY-MM-DD>-<slug>/`. Cien features no dejan cien specs vigentes: dejan las capacidades que el producto tiene, deduplicadas, más historia fuera del camino. El registro vivo es `specs/`; un `<NNNN>-<slug>/` suelto en la raíz significa change abierto.

**SDD en varios PR.** `## Tasks` se divide en ``### PR <n> — <título> · rama `<rama>` ``, y cada artefacto de revisión agrega una sección por PR. Al mergear cada PR (menos el último), el `archiver` corre `hooks/feature-archive.sh <n> <sha del merge>`: la subsección del PR pasa a `feature-archive-PR<n>.md` y `feature.md` conserva un resumen de una línea, igual que la rotación de `05-apply-progress.md`. El sha del merge se resuelve con `git rev-parse`; el script no acepta uno que no sea un commit del repositorio.

**Retención de `_archive/`.** Archivar es mover, nunca borrar: el plugin no poda. La política la fija cada proyecto, y las opciones razonables son tres — dejarlo crecer (son archivos de texto, cuestan poco y git ya los comprime), podar por antigüedad conservando `gates.md` y `06-verify.md` de cada change (el registro de auditoría y la evidencia de verificación), o borrar la carpeta entera confiando en que el spec de capacidad y el historial de git ya guardan lo que importa. La primera es el default sensato hasta que el repo demuestre lo contrario.

## Gatekeeper de fases

El hook `pre-task` intercepta cada lanzamiento de agente y deniega si falta un insumo. La tabla completa está en `ORCHESTRATOR.md` §3.2; en resumen:

| Fase | Requiere |
|---|---|
| `proposer` | `explore` |
| `spec-writer` | `explore`, `proposal` |
| `designer` | `explore`, `proposal`, `spec` |
| `task-planner` | `spec`, `design` |
| `implementer` | `spec`, `design`, `tasks` **y GATE 1 aprobado** |
| `verifier` | + `apply-progress`, `evidence` |
| `code-reviewer` / `security-reviewer` | los artefactos de diseño + `apply-progress` |
| `implementer` | + `05-apply-progress.md` con ≤ `SDD_PROGRESS_KEEP_TASKS` tareas sin rotar |
| `implementer` | + en varios PR, ≤ `SDD_PROGRESS_KEEP_TASKS` tareas de PR terminados sin archivar en `feature.md` |
| `archiver` | `gates` |

En layout lite el insumo es una sección de `feature.md` (`## Log` con `L1` para todas las fases; `## Exploración` para proposer/designer; `## Specs` + `## Tasks` (+ `## Diseño` y GATE 1 en full) para el implementer, cuyo prompt además debe nombrar su `T#`), y ningún prompt pasa de `SDD_HANDOFF_MAX_CHARS`. En nivel `bugfix` (declarado en `<feature>/.level`) el conjunto se reduce y las fases de diseño quedan denegadas por no pertenecer al recorrido. Sin feature activa el hook no interviene.

---

## Tests

```bash
bash source/core/tests/e2e.sh
```

400 aserciones contra un repositorio git descartable que la suite crea y borra sola. Invoca cada hook con el mismo payload JSON que le manda el agente, así que ejercita el camino real y no una simulación: resolución de la raíz de artefactos en sus seis formas, el orden de búsqueda del archivo de configuración, la cadena completa de insumos del gatekeeper, los cuatro veredictos del GATE 1, el recorrido reducido de `bugfix`, los guardrails de secretos, PII, shell y git, la evidencia TDD capturada de una corrida de tests real, el cierre con reconciliación de capacidad y archivado, el GATE 2 automático de una SDD de 4 PR (fixtures en `tests/fixtures/multi-pr/`) y su archivado por PR, el Handoff del reporte de sesión, el aviso de sha inexistentes, y una sección que corre los mismos hooks con payload de Codex CLI, sin ninguna variable de entorno de Claude.

Solo necesita `bash`, `git` y `jq`; si además hay `node`, la evidencia sale de una corrida real en vez de un payload equivalente. Sale 0 si todo pasa, 1 si algo falla. Corre en CI en cada push y PR, junto a `bash -n` y `shellcheck` sobre los seis hooks.

---

## Plantillas

| Plantilla | Destino |
|---|---|
| `templates/CLAUDE.md` | `CLAUDE.md` del proyecto: fuentes de verdad, stack, mapa de contextos, invariantes, comandos, git |
| `templates/sdd-hooks.env` | `.agentic/sdd-hooks.env` |
| `templates/invariants-skill/SKILL.md` | `.claude/skills/<producto>-invariants/SKILL.md` |
| `templates/pull_request_template.md` | `.github/pull_request_template.md` |

---

## Licencia

[MIT](../../LICENSE) © Jorge Diaz
