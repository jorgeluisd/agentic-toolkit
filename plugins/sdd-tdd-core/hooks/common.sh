#!/usr/bin/env bash
# Funciones comunes de los hooks. Se hace `source` desde cada script.
# Sin `set -e`: un grep que no matchea devuelve 1 y abortaría el hook.

# Configuración: el archivo del proyecto (KEY=VALUE, una por línea) manda. Se busca
# .agentic/sdd-hooks.env y, si no está, .claude/sdd-hooks.env (compatibilidad con
# repos adoptados antes de 2.0.0). El userConfig del plugin
# (CLAUDE_PLUGIN_OPTION_<KEY>, solo en Claude Code) es el fallback, pensado para
# instalaciones a nivel de usuario compartidas por varios repos, donde cada repo
# declara sus propios valores.
#
# Estos hooks corren igual en Claude Code y en Codex CLI: el esquema de payload y
# de decisión es el mismo. En OpenCode los invoca el shim de .opencode/plugins/.
#
# La raíz de la SESIÓN (SDD_PROJECT_DIR, CLAUDE_PROJECT_DIR o cwd) no tiene por
# qué ser un repositorio: abierta en una carpeta que contiene varios repos apunta
# a la contenedora, ahí no está el sdd-hooks.env y la configuración del repo se
# ignora en silencio (guardrail de producción inerte, evidencia en un _unassigned
# fuera de todo repositorio). El ancla buena es lo que la herramienta está
# tocando: `read_input` la saca del payload y vuelve a resolver la raíz.

# Claves que el archivo del proyecto puede definir. Se guarda lo que traía el
# entorno para que una re-resolución recargue desde cero: si no, el repositorio B
# hereda las claves que el archivo de A definió y B no.
SDD_KEYS="SDD_PROD_MARKERS SDD_BASE_BRANCH SDD_TENANT_FIELD SDD_ARTIFACT_STORE SDD_ARTIFACTS_DIR SDD_PROGRESS_KEEP_TASKS SDD_COMMENT_MAX_BLOCK SDD_COMMENT_MAX_PCT SDD_TEST_CMD_RE SDD_AUTONOMY SDD_HUMAN_PATHS SDD_DOCS_AUTO_PATHS SDD_DOCS_HUMAN_PATHS SDD_LAYOUT SDD_HANDOFF_MAX_CHARS SDD_HIGH_RISK_PATHS SDD_REPORTS_DIR SDD_DEPLOY_GUARD"
for _k in $SDD_KEYS; do eval "_sdd_env_$_k=\${$_k:-}"; done

# _sdd_env_file <raíz>: ruta del archivo de configuración del repositorio, en orden
# de precedencia. .agentic/ es el nombre neutral; .claude/ se sigue aceptando para
# no romper los repos adoptados antes de 2.0.0. Devuelve 1 si no hay ninguno.
_sdd_env_file() {
  local d="$1" f
  for f in .agentic/sdd-hooks.env .claude/sdd-hooks.env; do
    [ -f "$d/$f" ] && { printf "%s" "$d/$f"; return 0; }
  done
  return 1
}

# _sdd_local_store <raíz>: carpeta del store no versionado. .agentic/sdd es el
# nombre neutral; si el repo ya tiene .claude/sdd de una adopción previa, se respeta.
_sdd_local_store() {
  [ -d "$1/.claude/sdd" ] && [ ! -d "$1/.agentic/sdd" ] && { printf "%s" ".claude/sdd"; return 0; }
  printf "%s" ".agentic/sdd"
}

# _sdd_climb <ruta absoluta>: sube hasta el primer directorio que parezca la raíz
# de un repositorio. `.git` puede ser un archivo y no un directorio (worktrees,
# submódulos): por eso -e. Devuelve 1 si no encuentra ninguno.
_sdd_climb() {
  local d="$1"
  case "$d" in /*) ;; *) return 1 ;; esac
  [ -d "$d" ] || d="${d%/*}"
  while [ -n "$d" ] && [ "$d" != "/" ]; do
    _sdd_env_file "$d" >/dev/null && { printf "%s" "$d"; return 0; }
    [ -e "$d/.git" ] && { printf '%s' "$d"; return 0; }
    d="${d%/*}"
  done
  return 1
}

# _sdd_in_session_tree <ruta>: la ruta está en la misma rama del árbol que la raíz
# de la sesión (arriba o abajo de ella). Acota la heurística del comando, que
# puede traer la ruta de un binario o de un repositorio ajeno: /opt/homebrew y
# muchos $HOME son repositorios git, y ahí no va ni la evidencia ni nada.
_sdd_in_session_tree() {
  case "$_sdd_base" in "$1"|"$1"/*) return 0 ;; esac
  case "$1" in "$_sdd_base"/*) return 0 ;; esac
  return 1
}

# _sdd_configure <raíz>: fija PROJECT_DIR y todo lo que se deriva de él.
_sdd_configure() {
  local k _opt _pkg _end
  PROJECT_DIR="$1"
  for k in $SDD_KEYS; do eval "$k=\$_sdd_env_$k"; done
  _end="$(_sdd_env_file "$PROJECT_DIR")"
  if [ -n "$_end" ]; then
    # shellcheck disable=SC1091
    set -a; . "$_end"; set +a
  fi
  PROD_MARKERS="${SDD_PROD_MARKERS:-${CLAUDE_PLUGIN_OPTION_PROD_MARKERS:-}}"
  BASE_BRANCH="${SDD_BASE_BRANCH:-${CLAUDE_PLUGIN_OPTION_BASE_BRANCH:-develop}}"
  TENANT_FIELD="${SDD_TENANT_FIELD:-${CLAUDE_PLUGIN_OPTION_TENANT_FIELD:-}}"
  # Store de artefactos: política que siguen los agentes (repo | local | engram).
  # ARTIFACTS_DIR es dónde se materializan los archivos; siempre existe, porque los
  # hooks escriben en disco aunque los artefactos narrativos vivan en memoria.
  # Acepta ruta relativa al proyecto (docs/sdd), absoluta (/tmp/sdd) o con ~.
  ARTIFACT_STORE="${SDD_ARTIFACT_STORE:-${CLAUDE_PLUGIN_OPTION_ARTIFACT_STORE:-repo}}"
  ARTIFACTS_DIR="${SDD_ARTIFACTS_DIR:-${CLAUDE_PLUGIN_OPTION_ARTIFACTS_DIR:-}}"
  [ -z "$ARTIFACTS_DIR" ] && { [ "$ARTIFACT_STORE" = repo ] && ARTIFACTS_DIR="docs/sdd" || ARTIFACTS_DIR="$(_sdd_local_store "$PROJECT_DIR")"; }
  case "$ARTIFACTS_DIR" in
    "~/"*) ARTIFACTS_ROOT="$HOME/${ARTIFACTS_DIR#\~/}" ;;
    /*)    ARTIFACTS_ROOT="$ARTIFACTS_DIR" ;;
    *)     ARTIFACTS_ROOT="$PROJECT_DIR/$ARTIFACTS_DIR" ;;
  esac
  ARTIFACTS_ROOT="${ARTIFACTS_ROOT%/}"
  # Tareas cuyo detalle se conserva en 05-apply-progress.md antes de rotar. El
  # implementer relee ese archivo en cada tarea: sin rotar, el costo crece
  # cuadráticamente (la tarea N relee el detalle de las N-1 anteriores).
  PROGRESS_KEEP_TASKS="${SDD_PROGRESS_KEEP_TASKS:-${CLAUDE_PLUGIN_OPTION_PROGRESS_KEEP_TASKS:-10}}"
  case "$PROGRESS_KEEP_TASKS" in ""|*[!0-9]*) PROGRESS_KEEP_TASKS=10 ;; esac
  # Comentarios en código: bloque contiguo máximo y porcentaje máximo de líneas comentadas por archivo.
  COMMENT_MAX_BLOCK="${SDD_COMMENT_MAX_BLOCK:-${CLAUDE_PLUGIN_OPTION_COMMENT_MAX_BLOCK:-4}}"
  COMMENT_MAX_PCT="${SDD_COMMENT_MAX_PCT:-${CLAUDE_PLUGIN_OPTION_COMMENT_MAX_PCT:-15}}"
  # Regex que reconoce una corrida de tests (evidencia TDD). Default multi-stack.
  TEST_CMD_RE="${SDD_TEST_CMD_RE:-${CLAUDE_PLUGIN_OPTION_TEST_CMD_RE:-}}"
  # El gestor admite opciones globales entre el binario y el script, y un agente con el
  # cwd en la carpeta padre las usa: `pnpm --dir <ruta> test`, `pnpm -C <ruta> test`,
  # `npm --prefix <ruta> test`, `pnpm --filter <paquete> test`, `pnpm -r test`,
  # `yarn workspace <paquete> test`. El valor de la opción es opcional a propósito: si
  # fuera obligatorio, `-r test` se comería `test` como valor y la corrida no se
  # registraría. Incluye los comandos *agregados* de gate (check, verify, validate,
  # run ci): en la mayoría de los repos son los que de verdad corren la suite. `npm ci`
  # queda fuera — instala dependencias, no corre tests — por eso `ci` exige `run` delante.
  _opt='([[:space:]]+-{1,2}[a-z][a-z0-9-]*(=[^[:space:]]+)?([[:space:]]+[^-[:space:]][^[:space:]]*)?)*'
  _pkg="(pnpm|npm|yarn|bun|turbo)${_opt}([[:space:]]+workspace[[:space:]]+[^-[:space:]][^[:space:]]*)?${_opt}"
  _end='([[:space:]:]|$)'
  [ -z "$TEST_CMD_RE" ] && TEST_CMD_RE="(vitest|jest|mocha\
|${_pkg}[[:space:]]+(run[[:space:]]+)?test${_end}\
|${_pkg}[[:space:]]+(run[[:space:]]+)?(check|verify|validate)${_end}\
|${_pkg}[[:space:]]+run[[:space:]]+ci${_end}\
|tsc[[:space:]].*--noemit|phpunit|[[:space:]/]pest([[:space:]]|\$)|artisan[[:space:]]+test\
|composer[[:space:]]+test|phpstan|pytest|python[[:space:]]+-m[[:space:]]+(pytest|unittest)\
|mypy|go[[:space:]]+test|cargo[[:space:]]+test|dotnet[[:space:]]+test\
|mvn[[:space:]]+(test|verify)|gradle[[:space:]]+test|swift[[:space:]]+test|xcodebuild[[:space:]]+test)"
  # Autonomía de entrega: strict (default) deja push, PR y merge en manos del humano;
  # auto deja que el agente pushee, abra el PR y mergee hacia la rama base cuando el
  # GATE 2 automático quedó registrado para el HEAD exacto (gate2-auto.sh).
  AUTONOMY="${SDD_AUTONOMY:-${CLAUDE_PLUGIN_OPTION_AUTONOMY:-strict}}"
  case "$AUTONOMY" in strict|auto) ;; *) AUTONOMY=strict ;; esac
  # Rutas (regex grep -E) que, si el diff las toca, fuerzan el GATE 2 humano.
  HUMAN_PATHS="${SDD_HUMAN_PATHS:-${CLAUDE_PLUGIN_OPTION_HUMAN_PATHS:-}}"
  # Merge automático de PR que solo tocan documentación (modo auto): regex de rutas
  # que cuentan como docs (vacío = desactivado) y regex de rutas de docs que siguen
  # siendo decisión humana (ADR, pricing, legales...).
  DOCS_AUTO_PATHS="${SDD_DOCS_AUTO_PATHS:-${CLAUDE_PLUGIN_OPTION_DOCS_AUTO_PATHS:-}}"
  DOCS_HUMAN_PATHS="${SDD_DOCS_HUMAN_PATHS:-${CLAUDE_PLUGIN_OPTION_DOCS_HUMAN_PATHS:-(^|/)adrs?/}}"
  # Formato de los artefactos de una feature nueva: lite (default) reúne exploración,
  # propuesta, specs, diseño, tareas y log en un solo feature.md; classic mantiene un
  # archivo por fase (00-explore … 04-plan). Una feature que ya tiene artefactos classic
  # sigue en classic aunque el proyecto cambie de valor (feature_layout).
  LAYOUT="${SDD_LAYOUT:-${CLAUDE_PLUGIN_OPTION_LAYOUT:-lite}}"
  case "$LAYOUT" in lite|classic) ;; *) LAYOUT=lite ;; esac
  # Largo máximo del prompt con el que se lanza un agente del pipeline en layout lite.
  # El handoff es por referencia (ruta + T# + S#), no una paráfrasis del pedido. 0 = sin tope.
  HANDOFF_MAX_CHARS="${SDD_HANDOFF_MAX_CHARS:-${CLAUDE_PLUGIN_OPTION_HANDOFF_MAX_CHARS:-2000}}"
  case "$HANDOFF_MAX_CHARS" in ""|*[!0-9]*) HANDOFF_MAX_CHARS=2000 ;; esac
  # Rutas (regex grep -E) que suben el riesgo del diff a "alto": review doble a ciegas y
  # security obligatorios (review-plan.sh, gate2-auto.sh). Se suma a SDD_HUMAN_PATHS.
  HIGH_RISK_PATHS="${SDD_HIGH_RISK_PATHS:-${CLAUDE_PLUGIN_OPTION_HIGH_RISK_PATHS:-(^|/)(auth|security|payments?|billing|webhooks?|migrations?)/}}"
  # Carpeta de los reportes de sesión (session-report.sh). Se resuelve en reports_root.
  REPORTS_DIR="${SDD_REPORTS_DIR:-${CLAUDE_PLUGIN_OPTION_REPORTS_DIR:-}}"
  # Despliegues desde el agente: vacío = solo los patrones de producción de siempre;
  # ask pregunta; deny los prohíbe. Un valor que no se entiende cuenta como deny.
  DEPLOY_GUARD="${SDD_DEPLOY_GUARD:-${CLAUDE_PLUGIN_OPTION_DEPLOY_GUARD:-}}"
  case "$DEPLOY_GUARD" in ""|ask|deny) ;; *) DEPLOY_GUARD=deny ;; esac
  # Gestor de paquetes JS del proyecto (guardrail npm/yarn): solo si hay pnpm-lock.yaml.
  PNPM_PROJECT=0; [ -f "$PROJECT_DIR/pnpm-lock.yaml" ] && PNPM_PROJECT=1
  return 0
}

# Punto de partida, antes de ver ningún payload: la raíz de la sesión, trepada si
# resuelve. Sin repositorio ni configuración por ningún lado, queda como estaba.
_sdd_base="${SDD_PROJECT_DIR:-${CLAUDE_PROJECT_DIR:-$(pwd)}}"
_sdd_configure "$(_sdd_climb "$_sdd_base" || printf '%s' "$_sdd_base")"
# Referencia fija de la sesión. `sdd_reanchor` mueve PROJECT_DIR por llamada; estas
# dos no se mueven, y son contra las que se compara para saber si una llamada salió
# del repositorio de la sesión.
SDD_SESSION_PROJECT_DIR="$PROJECT_DIR"
SDD_SESSION_ARTIFACTS_ROOT="$ARTIFACTS_ROOT"
CROSS_REPO=0

_sdd_field() { printf '%s' "$1" | jq -r "$2 // \"\"" 2>/dev/null; }

# La ruta del comando es una heurística sobre la primera ruta absoluta que aparece.
_sdd_cmd_path() {
  local c
  c="$(_sdd_field "$1" '.tool_input.command')"
  [ -n "$c" ] || return 1
  c="$(printf '%s' "$c" | grep -oE '(^|[[:space:]=])/[^[:space:];|&)]+' | head -n 1 | sed -E 's/^[[:space:]=]//; s/["'"'"']+$//')"
  [ -n "$c" ] && _sdd_in_session_tree "$c" && printf '%s' "$c"
}

# _sdd_cmd_dir <comando> <cwd>: el directorio al que el comando dice apuntar,
# explícitamente. Primero el valor de una opción de directorio del gestor o de la
# herramienta (`pnpm --dir X`, `pnpm -C X`, `npm --prefix X`, `git -C X`,
# `make -C X`), y si no hay, el `cd` que abre el comando. Ambos son intención
# declarada, no heurística: por eso no se acotan al árbol de la sesión — el caso
# que arreglan es justamente correr los tests de otro repositorio. Una ruta
# relativa se resuelve contra el cwd de la llamada. Se exige que el directorio
# exista, que es lo que descarta un falso positivo como `grep -C 3`.
_sdd_cmd_dir() {
  local c="$1" base="$2" d=""
  [ -n "$c" ] || return 1
  c="$(shell_code "$c")"
  d="$(printf '%s' "$c" \
      | grep -oE '(^|[[:space:]])(--dir|--prefix|--cwd|-C)([[:space:]]+|=)[^[:space:];|&]+' \
      | head -n 1 | sed -E 's/^[[:space:]]*(--dir|--prefix|--cwd|-C)([[:space:]]+|=)//')"
  if [ -z "$d" ]; then
    d="$(printf '%s' "$c" \
        | grep -oE '(^|[[:space:];&|])cd[[:space:]]+[^[:space:];|&]+' \
        | head -n 1 | sed -E 's/^[[:space:];&|]*cd[[:space:]]+//')"
  fi
  [ -n "$d" ] || return 1
  d="$(printf '%s' "$d" | sed -E "s/^['\"]//; s/['\"]$//")"
  case "$d" in
    "~")   d="$HOME" ;;
    "~/"*) d="$HOME/${d#\~/}" ;;
    -*)    return 1 ;;
    /*)    ;;
    *)     [ -n "$base" ] || return 1; d="$base/$d" ;;
  esac
  [ -d "$d" ] || return 1
  printf '%s' "$d"
}

# _sdd_text_repo <texto>: el primer repositorio que nombra un texto libre (el
# prompt de un subagente, que no trae ni file_path ni command). Solo rutas
# absolutas que existen y trepan a una raíz; lo demás se ignora en silencio.
_sdd_text_repo() {
  local p r
  [ -n "$1" ] || return 1
  r="$(printf '%s' "$1" \
      | grep -oE '/[A-Za-z0-9._][^[:space:]`"'"'"'<>,:;()]*' \
      | while IFS= read -r p; do
          p="${p%/}"; p="${p%.}"
          [ -e "$p" ] || continue
          _sdd_climb "$p" && { printf '\n'; break; }
        done | head -n 1)"
  [ -n "$r" ] && printf '%s' "$r"
}

# _sdd_mark_cross: CROSS_REPO=1 cuando el repositorio resuelto no es el de la
# sesión. La evidencia de esa llamada lo deja escrito (WARN=repo-cruzado), para
# que una línea en el log de B diga de dónde salió.
_sdd_mark_cross() {
  CROSS_REPO=0
  [ -n "${SDD_SESSION_PROJECT_DIR:-}" ] || return 0
  [ "$PROJECT_DIR" = "$SDD_SESSION_PROJECT_DIR" ] || CROSS_REPO=1
  return 0
}

# sdd_reanchor <payload>: vuelve a resolver la raíz con lo que el payload dice que
# la herramienta está tocando. Orden de confianza: el archivo (Write/Edit/Read),
# el directorio que el comando declara (--dir/-C/cd), la primera ruta absoluta del
# comando (Bash, heurística acotada al árbol de la sesión), el cwd de la llamada, y
# recién al final la raíz de la sesión, que es la que puede estar equivocada.
# Cada ancla se paga solo si hace falta: el hook corre en cada herramienta que usa
# el agente, y un Write se resuelve con una sola llamada a jq.
sdd_reanchor() {
  local p d cwd f cd_dir
  CROSS_REPO=0
  p="$1"; [ -n "$p" ] || return 0
  cwd="$(_sdd_field "$p" '.cwd')"
  f="$(_sdd_field "$p" '.tool_input.file_path')"
  cd_dir="$(_sdd_cmd_dir "$(_sdd_field "$p" '.tool_input.command')" "$cwd")"
  if d="$(_sdd_climb "$f")" ||
     d="$(_sdd_climb "$cd_dir")" ||
     d="$(_sdd_climb "$(_sdd_cmd_path "$p")")" ||
     d="$(_sdd_climb "$cwd")"
  then
    [ "$d" = "$PROJECT_DIR" ] || _sdd_configure "$d"
  fi
  # Dónde corre de verdad la llamada: el directorio que el comando declara, si no
  # el cwd del payload. Es lo que decide el worktree, y con él la feature activa.
  case "$f" in /*) SDD_RUN_DIR="${f%/*}" ;; *) SDD_RUN_DIR="${cd_dir:-$cwd}" ;; esac
  _SDD_WT_DONE=0
  _sdd_mark_cross
}

# Feature activa POR WORKTREE. Los worktrees de un repo suelen compartir la raíz
# de artefactos (docs/sdd/ por symlink, o una ruta absoluta), y un único
# <raíz>/.current hacía que dos sesiones en paralelo —una por worktree— anotaran
# sus corridas en la misma feature. El puntero vive en el git dir propio de cada
# worktree (`<git dir>/sdd-current`), que no se versiona ni se comparte.
# <raíz>/.current queda como compatibilidad, y solo para el checkout principal:
# un worktree enlazado sin puntero no tiene feature activa.
#
# sdd_worktree: fija WORKTREE_DIR (toplevel), WORKTREE_GIT_DIR, WORKTREE_MAIN
# (1 = checkout principal) y WORKTREE_BRANCH a partir de SDD_RUN_DIR. Fuera de un
# repositorio git quedan vacíos y rige el comportamiento de siempre.
SDD_RUN_DIR=""; _SDD_WT_DONE=0
sdd_worktree() {
  [ "$_SDD_WT_DONE" = 1 ] && return 0
  _SDD_WT_DONE=1
  WORKTREE_DIR=""; WORKTREE_GIT_DIR=""; WORKTREE_MAIN=0; WORKTREE_BRANCH=""
  local d="${SDD_RUN_DIR:-$PROJECT_DIR}" common
  case "$d" in /*) ;; *) return 0 ;; esac
  while [ -n "$d" ] && [ ! -d "$d" ]; do d="${d%/*}"; done
  [ -n "$d" ] || return 0
  WORKTREE_DIR="$(git -C "$d" rev-parse --show-toplevel 2>/dev/null)" || { WORKTREE_DIR=""; return 0; }
  [ -n "$WORKTREE_DIR" ] || return 0
  WORKTREE_GIT_DIR="$(git -C "$d" rev-parse --absolute-git-dir 2>/dev/null)"
  common="$(git -C "$d" rev-parse --git-common-dir 2>/dev/null)"
  case "$common" in /*) ;; *) common="$d/$common" ;; esac
  [ "$(cd "$WORKTREE_GIT_DIR" 2>/dev/null && pwd -P)" = "$(cd "$common" 2>/dev/null && pwd -P)" ] && WORKTREE_MAIN=1
  WORKTREE_BRANCH="$(git -C "$d" symbolic-ref --short -q HEAD 2>/dev/null)" ||
    WORKTREE_BRANCH="detached@$(git -C "$d" rev-parse --short HEAD 2>/dev/null)"
  return 0
}

# active_feature: la carpeta de la feature activa del worktree donde corre la
# llamada. Devuelve 1 si ese worktree no tiene ninguna.
active_feature() {
  local f=""
  sdd_worktree
  if [ -n "$WORKTREE_GIT_DIR" ] && [ -f "$WORKTREE_GIT_DIR/sdd-current" ]; then
    f="$(tr -d '[:space:]' < "$WORKTREE_GIT_DIR/sdd-current")"
  elif [ -z "$WORKTREE_DIR" ] || [ "$WORKTREE_MAIN" = 1 ]; then
    [ -f "$ARTIFACTS_ROOT/.current" ] && f="$(tr -d '[:space:]' < "$ARTIFACTS_ROOT/.current")"
  fi
  [ -n "$f" ] || return 1
  printf '%s' "$f"
}

# worktree_origin: `wt=<toplevel> branch=<rama>`, el origen de una corrida para la
# línea de evidencia. Vacío fuera de un repositorio git.
worktree_origin() {
  sdd_worktree
  [ -n "$WORKTREE_DIR" ] && printf 'wt=%s branch=%s' "$WORKTREE_DIR" "$WORKTREE_BRANCH"
}

# main_checkout: raíz del checkout principal del repositorio (la del proyecto fuera de git).
main_checkout() {
  local main common
  sdd_worktree
  main="${WORKTREE_DIR:-$PROJECT_DIR}"
  if [ -n "$WORKTREE_DIR" ]; then
    common="$(git -C "$WORKTREE_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
    [ -n "$common" ] && main="$(dirname "$common")"
  fi
  printf '%s' "$main"
}

# reports_root: carpeta de los reportes de sesión. Relativa se resuelve contra el
# checkout principal, para que todos los worktrees escriban en el mismo lugar; con
# ~ o absoluta se usa tal cual. Vacía = .agentic/reports del checkout principal.
reports_root() {
  local d="$REPORTS_DIR" main
  main="$(main_checkout)"
  [ -n "$d" ] || d=".agentic/reports"
  case "$d" in
    "~/"*) d="$HOME/${d#\~/}" ;;
    /*) ;;
    *) d="$main/$d" ;;
  esac
  printf '%s' "${d%/}"
}

# reports_shared: SDD_REPORTS_DIR está definida y resuelve fuera del checkout principal,
# o sea que otras sesiones pueden leerla. Es la condición de todo lo que coordina
# sesiones (aviso, consultas, bandeja, índice): sin ella nada cambia. Compara con -ef
# porque la misma carpeta puede nombrarse por un symlink o con otras mayúsculas.
reports_shared() {
  local d main
  [ -n "$REPORTS_DIR" ] || return 1
  main="$(main_checkout)"; d="$(reports_root)"
  while [ -n "$d" ] && [ ! -d "$d" ]; do d="${d%/*}"; done
  d="$(cd "${d:-/}" 2>/dev/null && pwd -P)" || return 1
  while :; do
    [ "$d" -ef "$main" ] || [ "$d" -ef "${WORKTREE_DIR:-$main}" ] && return 1
    [ "$d" = / ] && return 0
    d="${d%/*}"; d="${d:-/}"
  done
}

# Último reporte de ESTE worktree: `<rol> <AAAA-MM-DD> <HH:MM:SS>` en su git dir, como
# sdd-current. La carpeta compartida no alcanza para saberlo: el reporte de otro rol
# no es el propio, y ningún hook conoce el rol de la sesión.
report_mark() {
  sdd_worktree
  [ -n "$WORKTREE_GIT_DIR" ] && printf '%s %s %s\n' "$1" "$2" "$3" >| "$WORKTREE_GIT_DIR/sdd-report-last"
}
report_last() {
  sdd_worktree
  [ -n "$WORKTREE_GIT_DIR" ] && cat "$WORKTREE_GIT_DIR/sdd-report-last" 2>/dev/null
}

# report_due <ocasión>: con carpeta compartida y sin reporte de hoy de este worktree,
# imprime el aviso. Devuelve 1, sin imprimir, si no falta nada. Nunca bloquea.
report_due() {
  local last role
  sdd_worktree
  [ -n "$WORKTREE_GIT_DIR" ] && reports_shared || return 1
  last="$(report_last)"; role="${last%% *}"
  case "$last" in *" $(date +%F) "*) return 1 ;; esac
  printf 'AVISO reporte: %s. Falta el reporte de hoy: otras sesiones leen esa carpeta y no ven este avance. Agrégalo con session-report.sh %s (delivery-workflow §10b).' "$1" "${role:-<rol>}"
}

# report_activity_today: hoy se modificó un artefacto de una feature abierta. En el
# checkout principal mira todas, porque el puntero puede haber quedado en una vieja; en
# un worktree enlazado solo la suya, que las demás pueden ser de otra sesión. La fecha
# del archivo no alcanza, porque cambiar de rama o clonar también la toca: además tiene
# que estar sin commitear, o commiteado hoy por la identidad del repo.
report_activity_today() {
  local where="$ARTIFACTS_ROOT" depth=2 f touched dirty
  sdd_worktree
  [ "$WORKTREE_MAIN" = 1 ] || { f="$(active_feature)" || return 1; where="$ARTIFACTS_ROOT/$f"; depth=1; }
  [ -d "$where" ] || return 1
  touched="$(cd "$where" && find . -mindepth "$depth" -maxdepth "$depth" -name '*.md' ! -path './_*' -newermt "$(date +%F) 00:00:00" 2>/dev/null | sed 's#^\./##')"
  [ -n "$touched" ] || return 1
  git -C "$where" rev-parse --git-dir >/dev/null 2>&1 || return 0
  dirty="$(git -C "$where" -c core.quotePath=false ls-files -m -o 2>/dev/null)"
  [ -n "$dirty" ] && printf '%s\n' "$touched" | grep -Fxq -- "$dirty" && return 0
  [ -n "$(git -C "$where" log -1 --format=%h --since="$(date +%F) 00:00:00" --fixed-strings --author="<$(git -C "$where" config user.email)>" -- . 2>/dev/null)" ]
}

# on_base_branch: el worktree está parado en la rama base (o main/master).
on_base_branch() {
  sdd_worktree
  case "$WORKTREE_BRANCH" in main|master|"$BASE_BRANCH") return 0 ;; esac
  return 1
}

# docs_only_diff: el diff contra la rama base no está vacío, todos sus archivos caen
# en SDD_DOCS_AUTO_PATHS y ninguno en SDD_DOCS_HUMAN_PATHS ni en SDD_HUMAN_PATHS.
docs_only_diff() {
  local wt base files
  [ -n "$DOCS_AUTO_PATHS" ] || return 1
  wt="${WORKTREE_DIR:-$PROJECT_DIR}"
  base="$BASE_BRANCH"
  git -C "$wt" rev-parse -q --verify "origin/$BASE_BRANCH" >/dev/null && base="origin/$BASE_BRANCH"
  files="$(git -C "$wt" diff --name-only "$base"...HEAD 2>/dev/null)" || return 1
  [ -n "$files" ] || return 1
  printf '%s\n' "$files" | grep -Ev "$DOCS_AUTO_PATHS" | grep -q . && return 1
  printf '%s\n' "$files" | grep -Eq "$DOCS_HUMAN_PATHS" && return 1
  [ -n "$HUMAN_PATHS" ] && printf '%s\n' "$files" | grep -Eq "$HUMAN_PATHS" && return 1
  return 0
}

# guard_config_changed: el sdd-hooks.env del worktree no es el de la rama base (cambiado,
# commiteado o no, o nuevo y sin ignorar). Ese archivo define qué puede hacer el agente
# solo, así que un cambio suyo nunca se aprueba a sí mismo.
guard_config_changed() {
  local wt base mb f
  sdd_worktree
  wt="${WORKTREE_DIR:-$PROJECT_DIR}"; base="$BASE_BRANCH"
  git -C "$wt" rev-parse -q --verify "origin/$BASE_BRANCH" >/dev/null && base="origin/$BASE_BRANCH"
  mb="$(git -C "$wt" merge-base "$base" HEAD 2>/dev/null)" || return 0
  for f in .agentic/sdd-hooks.env .claude/sdd-hooks.env; do
    if git -C "$wt" cat-file -e "$mb:$f" 2>/dev/null; then
      git -C "$wt" diff --quiet "$mb" -- "$f" || return 0
    elif [ -f "$wt/$f" ] && ! git -C "$wt" check-ignore -q "$f"; then
      return 0
    fi
  done
  return 1
}

# gate2_recorded_for_head: la feature activa tiene un `GATE 2 · auto · sha: <sha>` que
# cubre el HEAD actual. Un gate aprueba un sha concreto: vale para ese sha o para
# commits posteriores que solo tocan la raíz de artefactos (el commit que versiona el
# propio gates.md, el cierre del archiver). Cualquier otro commit lo invalida.
gate2_recorded_for_head() {
  local f head g wt sha rel changed
  f="$(active_feature)" || return 1
  g="$ARTIFACTS_ROOT/$f/gates.md"
  [ -f "$g" ] || return 1
  wt="${WORKTREE_DIR:-$PROJECT_DIR}"
  head="$(git -C "$wt" rev-parse HEAD 2>/dev/null)" || return 1
  sha="$(sed -nE 's/^GATE 2 · auto · sha: ([0-9a-f]{40})$/\1/p' "$g" | tail -n 1)"
  [ -n "$sha" ] || return 1
  [ "$sha" = "$head" ] && return 0
  case "$ARTIFACTS_ROOT" in "$wt"/*) rel="${ARTIFACTS_ROOT#"$wt"/}/" ;; *) return 1 ;; esac
  git -C "$wt" merge-base --is-ancestor "$sha" "$head" 2>/dev/null || return 1
  changed="$(git -C "$wt" diff --name-only "$sha" "$head" 2>/dev/null)" || return 1
  [ -z "$(printf '%s\n' "$changed" | grep -v '^$' | grep -v "^$rel")" ]
}

# hook_debug <mensaje>: traza opcional, solo con SDD_HOOKS_DEBUG=1. Para lo que no
# es un error sino una decisión deliberada de no hacer nada.
# Almacenes de credenciales del usuario, fuera de cualquier repo: claves SSH, sesiones y
# credenciales de AWS, tokens de gh (también en configs por carpeta, gh-<cuenta>), docker,
# kubernetes, GPG, gcloud. Se compara contra la ruta entera, no contra el basename, porque
# los nombres (credentials, config, hosts.yml) son genéricos.
CRED_STORE_RE='(^|/|~)\.ssh/|(^|/|~)\.aws/(credentials|sso/|login/|cli/cache/)|(^|/|~)\.config/gh[^/]*/hosts\.yml|(^|/|~)\.docker/config\.json|(^|/|~)\.kube/config|(^|/|~)\.gnupg/|(^|/|~)\.config/gcloud/(credentials|application_default|access_tokens|legacy_credentials)'

# Formato de los artefactos de la feature en <dir>: classic si ya tiene alguno de los
# archivos por fase, si no el configurado (LAYOUT). Así una feature en vuelo no cambia
# de formato a mitad de camino.
feature_layout() {
  local d="$1" f
  for f in 00-explore.md 01-proposal.md 02-spec.md 03-design.md 04-plan.md; do
    [ -f "$d/$f" ] && { printf classic; return 0; }
  done
  printf '%s' "$LAYOUT"
}

# ¿<archivo> tiene la sección `## <nombre>` con contenido (alguna línea no vacía antes de
# la sección siguiente)?
has_section() {
  [ -f "$1" ] || return 1
  awk -v h="## $2" '
    $0 == h || index($0, h " ") == 1 { on = 1; next }
    on && /^## / { exit }
    on && NF { found = 1; exit }
    END { exit found ? 0 : 1 }' "$1"
}

# Cuerpo de la sección `## <nombre>` de <archivo> (sin el título).
section_body() {
  awk -v h="## $2" '
    $0 == h || index($0, h " ") == 1 { on = 1; next }
    on && /^## / { exit }
    on { print }' "$1" 2>/dev/null
}

# --- SDD en varios PR -----------------------------------------------------------
# Una feature que se entrega en varios PR divide '## Tasks' (y en general '## Specs')
# en subsecciones `### PR <n> …`; los artefactos de revisión (06-verify, 07-review,
# 07-security) agregan una sección por PR. Lo que lee un gate es solo lo del PR en curso.

# feature_prs <feature.md>: números de las subsecciones `### PR <n>` de '## Tasks', en orden.
feature_prs() {
  section_body "$1" Tasks | sed -nE 's/^###[[:space:]]+PR[[:space:]]*([0-9]+)([^0-9].*)?$/\1/p'
}

# pr_tasks <archivo> <n>: las líneas de la subsección `### PR <n>` de '## Tasks'.
pr_tasks() {
  section_body "$1" Tasks | awk -v n="$2" '
    /^### / { on = ($0 ~ ("^###[[:space:]]+PR[[:space:]]*" n "([^0-9]|$)")); next }
    on { print }'
}

# current_pr <dir de la feature>: el PR en curso. Orden: SDD_PR, la subsección de
# '## Tasks' que nombra la rama del worktree entre backticks, y si no, la última
# subsección con alguna tarea cerrada (la primera, si ninguna tiene). Devuelve 1 si
# la feature no está dividida en PR.
current_pr() {
  local f="$1/feature.md" prs n="" p
  [ -f "$f" ] || return 1
  prs="$(feature_prs "$f")"
  [ -n "$prs" ] || return 1
  case "${SDD_PR:-}" in ""|*[!0-9]*) ;; *) printf '%s' "$SDD_PR"; return 0 ;; esac
  sdd_worktree
  if [ -n "$WORKTREE_BRANCH" ]; then
    n="$(section_body "$f" Tasks | grep -E '^###[[:space:]]+PR[[:space:]]*[0-9]+' | grep -F "\`$WORKTREE_BRANCH\`" \
      | head -n 1 | sed -nE 's/^###[[:space:]]+PR[[:space:]]*([0-9]+).*/\1/p')"
    [ -n "$n" ] && { printf '%s' "$n"; return 0; }
  fi
  for p in $prs; do
    pr_tasks "$f" "$p" | grep -Eq '^[[:space:]]*- \[[xX]\]' && n="$p"
  done
  printf '%s' "${n:-$(printf '%s\n' "$prs" | head -n 1)}"
}

# pr_region <archivo> <n>: las líneas de un artefacto de revisión que son del PR <n>.
# Un encabezado (#, ##, ###…) que nombra un `PR <m>` abre la región de ese PR; uno que
# no nombra ninguno sigue en la región en la que está. Lo anterior al primer encabezado
# con PR es del PR 1.
pr_region() {
  awk -v n="$2" '
    BEGIN { cur = 1 }
    /^#+[[:space:]]/ {
      if (match($0, /(^|[^A-Za-z])PR[[:space:]]*[0-9]+/)) {
        s = substr($0, RSTART, RLENGTH); sub(/^.*PR[[:space:]]*/, "", s); cur = s + 0
      }
    }
    cur == n + 0 { print }' "$1" 2>/dev/null
}

# cited_specs: las S# que citan las tareas de stdin, en el paréntesis que sigue al T#
# (`- [x] T3 (S2, S4–S6 + cierre) · …`). Expande rangos S4–S6 / S4-S6 / S4..S6.
cited_specs() {
  sed -nE 's/^[[:space:]]*- \[[ xX]\][[:space:]]*\**T[0-9]+\**[[:space:]]*\(([^)]*)\).*/\1/p' \
    | sed -E 's/(S[0-9]+)[[:space:]]*(–|-|\.\.)[[:space:]]*S?([0-9]+)/\1~\3/g' \
    | grep -Eo 'S[0-9]+(~[0-9]+)?' \
    | awk -F'~' '{ a = substr($1, 2) + 0; b = ($2 == "" ? a : $2 + 0); for (i = a; i <= b && i - a < 200; i++) print "S" i }' \
    | sort -u
}

# fail_free: quita de stdin las negaciones de FAIL («no es FAIL», «sin FAIL», «0 FAIL»,
# «0 checks en FAIL», «ningún FAIL»), para que un renglón que las dice no cuente como FAIL.
fail_free() {
  sed -E 's/([Nn]o[[:space:]]+(es|son|era|fue|da|dan|cuenta[n]?[[:space:]]+como)([[:space:]]+un)?|[Ss]in|[Nn]ingún|0[[:space:]]+(checks?[[:space:]]+)?(en[[:space:]]+)?)[[:space:]]*FAIL//g'
}

# gate2_human_marks <archivo> [<n>]: las líneas `GATE 2: …` que piden un GATE 2 humano
# sin condición. «GATE 2: humano si toca X» es la regla con la que se decide, no la
# decisión. En una feature de varios PR, una línea que nombra PR solo cuenta para el
# PR <n> si la frase que lo nombra dice humano.
GATE2_COND_RE='humano[^A-Za-z]*(solo[[:space:]]+|únicamente[[:space:]]+)?(si|cuando|en[[:space:]]+caso|salvo|siempre[[:space:]]+que)([^A-Za-z]|$)'
gate2_human_marks() {
  local file="$1" pr="${2:-}" line body
  [ -f "$file" ] || return 0
  grep -Ei '^[[:space:]]*(#+[[:space:]]+|[-*][[:space:]]+)?\**GATE 2\**[[:space:]]*:' "$file" 2>/dev/null \
  | while IFS= read -r line; do
      body="$(printf '%s' "$line" | sed -E 's/^[^:]*:[*[:space:]]*//')"
      if [ -n "$pr" ] && printf '%s' "$body" | grep -Eq '(^|[^A-Za-z])PR[[:space:]]*[0-9]+'; then
        printf '%s\n' "$body" | awk '{ gsub(/\. |;/, "\n"); print }' \
          | grep -E "(^|[^A-Za-z])PR[[:space:]]*$pr([^0-9]|\$)" | grep -Ei 'humano' \
          | grep -Eiv "$GATE2_COND_RE" | grep -q . && printf '%s\n' "$line"
      else
        printf '%s' "$body" | grep -Eiq '^[`*_]*humano' && ! printf '%s' "$body" | grep -Eiq "^[\`*_]*$GATE2_COND_RE" \
          && printf '%s\n' "$line"
      fi
    done
}

# unknown_shas <dir del repo>: de los tokens de stdin que parecen un sha (7 a 40
# caracteres hexadecimales con al menos un dígito y una letra, fuera de un UUID o un
# color), los que no son un commit de ese repositorio. Una sola llamada a git.
unknown_shas() {
  local repo="$1" toks
  toks="$(LC_ALL=C tr -c '0-9A-Za-z#\n-' '\n' | grep -E '^[0-9a-f]{7,40}$' | grep -E '[0-9]' | grep -E '[a-f]' | sort -u | head -n 60)"
  [ -n "$toks" ] || return 0
  git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || return 0
  printf '%s\n' "$toks" | sed 's/$/^{commit}/' | git -C "$repo" cat-file --batch-check 2>/dev/null \
    | sed -nE 's/^([0-9a-f]+)\^\{commit\} (missing|ambiguous)$/\1/p'
}

# Archivos del diff de la rama contra la base (origin/<base> si existe), uno por línea.
branch_diff_files() {
  local wt="${WORKTREE_DIR:-$PROJECT_DIR}" base="$BASE_BRANCH"
  git -C "$wt" rev-parse -q --verify "origin/$BASE_BRANCH" >/dev/null 2>&1 && base="origin/$BASE_BRANCH"
  git -C "$wt" diff --name-only "$base"...HEAD 2>/dev/null
}

# Riesgo del diff para decidir cuánto se gasta en revisarlo (review-plan.sh, gate2-auto.sh):
#   alto  -> alguna ruta de SDD_HIGH_RISK_PATHS o SDD_HUMAN_PATHS
#   bajo  -> solo tests, documentación (docs/, README, CHANGELOG) o artefactos del pipeline
#   medio -> el resto
# Lee los archivos por stdin. Un diff vacío es bajo.
TEST_PATH_RE='(^|/)(tests?|__tests__|specs?|testdata|fixtures)/|\.(test|spec)\.[A-Za-z0-9]+$|_test\.go$'
risk_tier() {
  local f tier=bajo rel_root
  rel_root="${ARTIFACTS_ROOT#"${WORKTREE_DIR:-$PROJECT_DIR}"/}"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if { [ -n "$HIGH_RISK_PATHS" ] && printf '%s' "$f" | grep -Eq "$HIGH_RISK_PATHS"; } \
       || { [ -n "$HUMAN_PATHS" ] && printf '%s' "$f" | grep -Eq "$HUMAN_PATHS"; }; then
      printf alto; return 0
    fi
    case "$f" in "$rel_root"/*|docs/*|*/docs/*|README*|*/README*|CHANGELOG*|*/CHANGELOG*) continue ;; esac
    printf '%s' "$f" | grep -Eq "$TEST_PATH_RE" && continue
    tier=medio
  done
  printf '%s' "$tier"
}

hook_debug() { [ "${SDD_HOOKS_DEBUG:-0}" = 1 ] && hook_diag "debug: $1"; return 0; }

# is_test_run <comando>: 0 si alguno de los segmentos del comando ejecuta tests.
# Quita cadenas entre comillas y descarta segmentos cuyo primer verbo es de
# impresión/lectura (echo, printf, cat, grep, git, sed...) para que "echo pnpm test"
# o git commit -m "run vitest" no cuenten como evidencia.
#
# El cuerpo de un heredoc es dato, no comando: sin quitarlo, escribir "corre
# vitest" dentro de un heredoc se registra como corrida de tests. Se conserva la
# línea que lo abre (ahí sí hay un comando) y se descarta hasta el delimitador.
strip_heredocs() {
  awk '
    inhd { l=$0; sub(/^[ \t]+/,"",l); if (l==delim) inhd=0; next }
    match($0, /<<-?[ \t]*["\047]?[A-Za-z_][A-Za-z0-9_]*["\047]?[ \t]*$/) {
      delim=substr($0,RSTART,RLENGTH)
      sub(/^<<-?[ \t]*/,"",delim); gsub(/["\047]/,"",delim); sub(/[ \t]+$/,"",delim)
      inhd=1
    }
    { print }'
}
# shell_code <comando>: el comando sin lo que es dato. El cuerpo de un heredoc se
# escribe en un archivo o se manda por stdin, no se ejecuta: un doc que menciona
# `git commit --no-verify` no es un `git commit --no-verify`, y los guardrails que miran el
# comando crudo lo denegaban igual. La excepcion es el heredoc que alimenta a un
# interprete de shell (`bash <<'EOF'`, `sh -s <<EOF`, `. /dev/stdin <<EOF`): ahi el
# cuerpo SI se ejecuta y se conserva entero. El criterio es conservador a proposito
# — ante la duda se mira de mas, que es el comportamiento de siempre.
shell_code() {
  case "$1" in *'<<'*) ;; *) printf '%s' "$1"; return 0 ;; esac
  if printf '%s' "$1" | grep -Eq '(^|[[:space:];&|(/])(env[[:space:]]+)?(bash|sh|zsh|ksh|dash|eval|source|\.)([[:space:]]|$)'; then
    printf '%s' "$1"
  else
    printf '%s' "$1" | strip_heredocs
  fi
}

# heredoc_bodies <comando>: el inverso de strip_heredocs, solo los cuerpos. Con
# `git commit -F - <<'EOF'` el cuerpo *es* el mensaje del commit.
heredoc_bodies() {
  awk '
    inhd { l=$0; sub(/^[ \t]+/,"",l); if (l==delim) { inhd=0; next } print; next }
    match($0, /<<-?[ \t]*["\047]?[A-Za-z_][A-Za-z0-9_]*["\047]?[ \t]*$/) {
      delim=substr($0,RSTART,RLENGTH)
      sub(/^<<-?[ \t]*/,"",delim); gsub(/["\047]/,"",delim); sub(/[ \t]+$/,"",delim)
      inhd=1
    }'
}

# commit_message <comando>: lo que va a quedar escrito en el mensaje —valores de
# -m/--message/--trailer y cuerpos de heredoc—, no el comando entero. La distinción
# importa: `delivery-workflow` §3 manda verificar cada commit con un grep que nombra
# los patrones de atribución, y mirar el comando completo denegaba esa verificación
# cuando iba encadenada al commit. Un mensaje por archivo (`-F notas.txt`) no se lee
# acá; a ese lo agarra la verificación post-commit de post-bash.sh sobre el commit real.
commit_message() {
  printf '%s' "$1" | grep -oE "(^|[[:space:]])(-m|--message|--trailer)(=|[[:space:]]+)('[^']*'|\"[^\"]*\"|[^[:space:]]+)"
  printf '%s' "$1" | heredoc_bodies
}
is_test_run() {
  local c stripped seg first
  c="$(shell_code "$1" | tr '[:upper:]' '[:lower:]' | tr '\n' ';')"
  stripped="$(printf '%s' "$c" | sed -E "s/'[^']*'//g; s/\"[^\"]*\"//g")"
  printf '%s\n' "$stripped" | sed -E 's/\|\||&&|;|\|/\n/g' | while IFS= read -r seg; do
    seg="$(printf '%s' "$seg" | sed -E 's/^[[:space:]]+//; s/^(cd [^ ]+ *)//; s/^([a-z_]+=[^ ]+ +)*//')"
    first="$(printf '%s' "$seg" | awk '{print $1}')"
    case "$first" in
      echo|printf|cat|grep|egrep|rg|tail|head|less|more|sed|awk|cut|wc|git|gh|ls|find|open|code|vim|nano|man|which|type|"") continue ;;
    esac
    printf '%s' "$seg" | grep -Eq "$TEST_CMD_RE" && { echo yes; break; }
  done | grep -q yes
}
# is_targeted_run <comando>: 0 si la corrida apunta a un archivo de test concreto
# o filtra un caso por nombre. Lo contrario es una suite completa (de proyecto o de
# paquete), que en el ciclo RED→GREEN es el antipatrón que `strict-tdd` prohíbe.
# Agnóstico de stack: un test dirigido nombra un archivo o pasa un filtro de caso
# (-t, -k, --testNamePattern, -run, --filter-name), venga del runner que venga.
is_targeted_run() {
  local c
  c="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr '\n' ' ')"
  # Un archivo de test nombrado explícitamente.
  printf '%s' "$c" | grep -Eq '[^[:space:]]+\.(spec|test|e2e-spec|integration\.spec)\.[a-z]+([[:space:]]|$)' && return 0
  printf '%s' "$c" | grep -Eq 'test_[a-z0-9_]+\.py|[a-z0-9_]+_test\.(py|go|rb|exs?)' && return 0
  # Un filtro de caso por nombre.
  printf '%s' "$c" | grep -Eq '(^|[[:space:]])(-t|-k|-run|--testnamepattern|--filter-name|--grep)([[:space:]]|=)' && return 0
  return 1
}

# evidence_dir: carpeta activa de artefactos donde se materializa la evidencia.
# Sin feature activa: el checkout principal (o un directorio fuera de git) va a
# _unassigned, como siempre; un worktree enlazado no anota nada (devuelve 1) — su
# corrida no es de ninguna feature, y _unassigned es compartido entre worktrees.
evidence_dir() {
  local f
  sdd_worktree
  if f="$(active_feature)"; then
    printf '%s/%s' "$ARTIFACTS_ROOT" "$f"
  elif [ -n "$WORKTREE_DIR" ] && [ "$WORKTREE_MAIN" = 0 ]; then
    return 1
  else
    printf '%s/_unassigned' "$ARTIFACTS_ROOT"
  fi
}

# hook_diag <mensaje>: un hook que no puede hacer su trabajo lo deja escrito. Sin
# esto un payload ilegible sale con exit 0 y es indistinguible de "no había nada
# que registrar", que es justo la ambigüedad que la evidencia mecánica evita.
hook_diag() {
  mkdir -p "$ARTIFACTS_ROOT" 2>/dev/null || return 0
  printf '%s | %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >> "$ARTIFACTS_ROOT/.hook-errors.log" 2>/dev/null
}

# Corrida de tests pendiente de resultado.
#
# post-bash.sh recibe el resultado de cada llamada Bash por PostToolUse (terminó en
# 0) o por PostToolUseFailure (falló) y limpia la marca de esa llamada. La marca es
# para cuando no llega ningún evento: PreToolUse la deja antes de lanzar la corrida,
# un archivo por tool_use_id en <feature>/.tdd-pending/, y la que nadie limpia se
# registra como exit=!0 sin salida. La concilian:
# - pre-bash.sh, solo las vencidas: una llamada en paralelo puede seguir corriendo, y
#   conciliarla antes de su evento registraría un rojo que no ocurrió. Vencida es más
#   vieja que el timeout máximo de Bash (10 min), con margen.
# - user-prompt.sh, todas: con el turno terminado ya no hay evento en camino.
PENDING_STALE_MIN=15
pending_dir() { local e; e="$(evidence_dir)" || return 1; printf '%s/.tdd-pending' "$e"; }
# Índice de carpetas de pendientes fuera del repositorio de la sesión. Con la
# resolución por comando, `cd <B> && <runner>` deja su marca en B, y user-prompt.sh
# —que concilia todo al cerrar el turno— resuelve contra el repositorio de la
# sesión y nunca la vería. Cada marca cruzada anota su carpeta acá, bajo la raíz
# de la sesión, que es la única que ese hook sí resuelve.
_sdd_pending_index() { printf '%s/.tdd-pending-dirs' "${SDD_SESSION_ARTIFACTS_ROOT:-$ARTIFACTS_ROOT}"; }
_pending_id() { local id; id="$(printf '%s' "$1" | tr -cd 'A-Za-z0-9_-' | cut -c1-100)"; printf '%s' "${id:-sin-id}"; }

mark_pending_test() {
  local d idx; d="$(pending_dir)" || return 0
  [ -f "$d" ] && _flush_pending_entry "$d" "$(_pending_log "$d")"
  mkdir -p "$d" 2>/dev/null || return 0
  if [ "${CROSS_REPO:-0}" = 1 ]; then
    idx="$(_sdd_pending_index)"
    mkdir -p "${idx%/*}" 2>/dev/null
    grep -qxF "$d" "$idx" 2>/dev/null || printf '%s\n' "$d" >> "$idx" 2>/dev/null
  fi
  printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    "$(printf '%s' "$1" | tr '\n\t' '  ' | sed -E "s#$SECRET_RE#[REDACTED]#g" | cut -c1-300)" \
    "$(worktree_origin)" \
    >| "$d/$(_pending_id "$2")" 2>/dev/null
}

clear_pending_test() {
  local d; d="$(pending_dir)" || return 0
  [ -d "$d" ] || return 0
  rm -f "$d/$(_pending_id "$1")" 2>/dev/null
  rmdir "$d" 2>/dev/null
  return 0
}

# _pending_log <carpeta de pendientes>: el log de evidencia que le corresponde.
# Se deriva de la carpeta y no de la configuración actual, porque la conciliación
# puede estar vaciando la carpeta de otro repositorio.
_pending_log() { printf '%s/tdd-evidence.log' "${1%/.tdd-pending}"; }

_flush_pending_entry() {
  local f="$1" log="$2" ts cmd origin warn
  [ -s "$f" ] || { rm -f "$f" 2>/dev/null; return 0; }
  # Marca: <ts> TAB <comando> TAB <origen>. La de antes de 2.3.0 no trae origen.
  ts="$(cut -f1 < "$f")"; cmd="$(cut -f2 < "$f")"; origin="$(cut -s -f3 < "$f")"
  rm -f "$f" 2>/dev/null
  warn="resultado-inferido-por-ausencia-de-PostToolUse"
  case "$log" in "${SDD_SESSION_ARTIFACTS_ROOT:-$ARTIFACTS_ROOT}"/*) ;; *) warn="$warn;repo-cruzado" ;; esac
  printf '%s | exit=!0 | %s | sin salida capturada%s | WARN=%s\n' \
    "$ts" "$cmd" "${origin:+ | $origin}" "$warn" >> "$log" 2>/dev/null
}

# _flush_pending_dir <carpeta> <all|stale>: concilia las marcas de una carpeta.
_flush_pending_dir() {
  local d="$1" mode="$2" log f
  log="$(_pending_log "$d")"
  # La marca de 1.4.x es un archivo sin tool_use_id: se concilia como entonces.
  if [ -f "$d" ]; then _flush_pending_entry "$d" "$log"; return 0; fi
  [ -d "$d" ] || return 0
  if [ "$mode" = all ]; then
    find "$d" -type f 2>/dev/null
  else
    find "$d" -type f -mmin "+$PENDING_STALE_MIN" 2>/dev/null
  fi | while IFS= read -r f; do _flush_pending_entry "$f" "$log"; done
  rmdir "$d" 2>/dev/null
  return 0
}

# flush_pending_test [all]: sin argumento concilia solo las marcas vencidas de la
# carpeta activa. Con `all` concilia además las de los repositorios cruzados que
# quedaron anotados en el índice: el turno terminó y no hay evento en camino.
flush_pending_test() {
  local mode="${1:-stale}" idx d here
  here="$(pending_dir)" && _flush_pending_dir "$here" "$mode"
  [ "$mode" = all ] || return 0
  idx="$(_sdd_pending_index)"
  [ -f "$idx" ] || return 0
  while IFS= read -r d; do
    [ -n "$d" ] && [ "$d" != "$here" ] && _flush_pending_dir "$d" all
  done < "$idx"
  rm -f "$idx" 2>/dev/null
  return 0
}

read_input() { INPUT="$(cat)"; sdd_reanchor "$INPUT"; }
jq_get() { _sdd_field "$INPUT" "$1"; }

# PreToolUse: pedir confirmación humana / denegar.
ask()  { printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":%s}}\n' "$(printf '%s' "$1" | jq -Rs .)"; }
deny() { printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$(printf '%s' "$1" | jq -Rs .)"; }
# deploy_guard <qué>: aplica SDD_DEPLOY_GUARD. Devuelve 1, sin imprimir, si está apagado.
deploy_guard() {
  case "$DEPLOY_GUARD" in
    deny) deny "GUARDRAIL DEPLOY: $1, y SDD_DEPLOY_GUARD=deny. La infraestructura se escribe y se prueba (synth, diff, tests); desplegarla es de un humano." ;;
    ask) ask "GUARDRAIL DEPLOY: $1. Confirma." ;;
    *) return 1 ;;
  esac
}
# PostToolUse: devolver el problema al agente para que lo corrija.
block_post() { printf '{"decision":"block","reason":%s}\n' "$(printf '%s' "$1" | jq -Rs .)"; }

# Patrones compartidos.
AI_TRAILER_RE='co-authored-by|claude-session|devin-session|generated with|anthropic|noreply@anthropic|openai\.com|devin\.ai'
SECRET_RE='(sk-[A-Za-z0-9]{16,}|eyJ[A-Za-z0-9_-]{30,}\.[A-Za-z0-9_-]{10,}|postgres(ql)?://[^[:space:]]+:[^[:space:]@]+@|AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE KEY-----)'
EMAIL_RE='[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
PHONE_RE='\+[0-9]{8,15}'
# Teléfonos sintéticos (los que sugieren los propios mensajes, p. ej. +10000000001):
# seis ceros seguidos o más. Se descartan antes de marcar PII.
SYNTH_PHONE_RE='0{6,}'
EXAMPLE_EMAIL_RE='@(example\.(com|org|net)|test\.local|localhost)'
