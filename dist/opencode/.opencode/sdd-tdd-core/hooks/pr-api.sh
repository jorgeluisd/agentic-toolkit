#!/usr/bin/env bash
# PR por la API REST de GitHub. No es un hook: lo corre el orquestador desde el worktree
# donde `gh pr` no sirve (las sesiones en la nube responden 403 a GraphQL). Sirve igual
# en una máquina local. Requiere gh y jq.
#
#   pr-api.sh open --title "<título>" --body-file <archivo>   # abre el PR contra la base
#   pr-api.sh checks <n>                                      # estado del CI del PR
#   pr-api.sh merge <n> [--method squash|merge] [--wait <min>]
#
# `merge` solo actúa en modo auto y comprueba contra la API lo que un hook no puede ver:
# que el PR va a la rama base del proyecto, que su head es el HEAD local cubierto por el
# GATE 2 (o es un PR solo de documentación) y que el CI está en verde. El merge va atado
# al sha: si alguien empuja otro commit en el medio, GitHub lo rechaza.
#
# Sale 0 si hizo lo pedido, 1 si se niega (el motivo va por stderr), 2 por uso incorrecto
# y 3 si el CI todavía no terminó o no hay ningún check.
. "$(dirname "$0")/common.sh"

usage() { sed -n '6,8p' "$0" | sed 's/^# *//' >&2; exit 2; }
no() { echo "NO: $1" >&2; exit 1; }

command -v gh >/dev/null && command -v jq >/dev/null || no "hacen falta gh y jq."
sdd_worktree
wt="${WORKTREE_DIR:-$PROJECT_DIR}"
head="$(git -C "$wt" rev-parse HEAD 2>/dev/null)" || no "no estás en un repositorio git."

# owner/repo son los dos últimos tramos del remoto: vale para github.com por https o ssh
# y para la URL del proxy de una sesión en la nube.
slug="$(git -C "$wt" remote get-url origin 2>/dev/null | sed -E 's#/*$##; s#\.git$##; s#^.*[/:]([^/:]+/[^/:]+)$#\1#')"
printf '%s' "$slug" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' || no "no pude leer owner/repo del remoto origin."

# get <ruta>: GET que exige una respuesta JSON; un error de red no se lee como «vacío».
get() {
  local out
  out="$(gh api "repos/$slug/$1" 2>/dev/null)" && printf '%s' "$out" | jq -e . >/dev/null 2>&1 \
    || { echo "NO: la API no respondió JSON para $1." >&2; return 1; }
  printf '%s' "$out"
}

# ci_state <sha>: imprime `verde`, `pendiente: …` o `rojo: …`. Suma los check runs y los
# commit statuses. Ningún check no es verde: un repo sin CI no se mergea solo.
ci_state() {
  local runs st bad wait total shown stn sts
  runs="$(get "commits/$1/check-runs?per_page=100")" || return 1
  st="$(get "commits/$1/status")" || return 1
  total="$(printf '%s' "$runs" | jq -r '.total_count // 0')"
  shown="$(printf '%s' "$runs" | jq -r '.check_runs | length')"
  [ "$total" = "$shown" ] || { echo "rojo: hay $total checks y la API devolvió $shown; revísalo a mano"; return 0; }
  bad="$(printf '%s' "$runs" | jq -r '[.check_runs[] | select(.status == "completed" and (.conclusion | IN("success","neutral","skipped") | not)) | .name] | join(", ")')"
  wait="$(printf '%s' "$runs" | jq -r '[.check_runs[] | select(.status != "completed") | .name] | join(", ")')"
  stn="$(printf '%s' "$st" | jq -r '.total_count // 0')"; sts="$(printf '%s' "$st" | jq -r '.state // ""')"
  [ "$stn" != 0 ] && case "$sts" in
    success) ;;
    pending) wait="${wait:+$wait, }commit status" ;;
    *) bad="${bad:+$bad, }commit status" ;;
  esac
  if [ -n "$bad" ]; then echo "rojo: $bad"
  elif [ -n "$wait" ]; then echo "pendiente: $wait"
  elif [ "$total" = 0 ] && [ "$stn" = 0 ]; then echo "pendiente: ningún check para ${1:0:12}"
  else echo verde; fi
}

action="${1:-}"; [ $# -gt 0 ] && shift
case "$action" in
  open)
    title=""; body=""
    while [ $# -gt 0 ]; do case "$1" in
      --title) title="${2:-}"; shift; [ $# -gt 0 ] && shift ;;
      --body-file) body="${2:-}"; shift; [ $# -gt 0 ] && shift ;;
      *) usage ;;
    esac; done
    [ -n "$title" ] && [ -f "$body" ] || usage
    on_base_branch && no "estás en la rama base ($WORKTREE_BRANCH)."
    case "$WORKTREE_BRANCH" in ""|detached@*) no "el worktree no está en una rama." ;; esac
    { printf '%s\n' "$title"; cat "$body"; } | grep -Eiq "$AI_TRAILER_RE" && no "el título o el cuerpo llevan atribución de IA."
    list="$(get "pulls?state=open&base=$BASE_BRANCH&head=${slug%%/*}:$WORKTREE_BRANCH")" || exit 1
    if [ "$(printf '%s' "$list" | jq -r 'length')" != 0 ]; then
      printf '%s' "$list" | jq -r '.[0] | "PR #\(.number) ya abierto: \(.html_url)"'; exit 0
    fi
    out="$(gh api -X POST "repos/$slug/pulls" -f "title=$title" -f "base=$BASE_BRANCH" -f "head=$WORKTREE_BRANCH" -f "body=$(cat "$body")")" \
      || no "GitHub rechazó el PR. ¿La rama está pusheada?"
    printf '%s' "$out" | jq -r '"PR #\(.number) abierto: \(.html_url)"' ;;

  checks|merge)
    n="${1:-}"; [ $# -gt 0 ] && shift
    case "$n" in ""|*[!0-9]*) usage ;; esac
    method=squash; mins=0
    while [ $# -gt 0 ]; do case "$1" in
      --method) method="${2:-}"; shift; [ $# -gt 0 ] && shift ;;
      --wait) mins="${2:-}"; shift; [ $# -gt 0 ] && shift ;;
      *) usage ;;
    esac; done
    case "$method" in squash|merge) ;; *) usage ;; esac
    case "$mins" in ""|*[!0-9]*) usage ;; esac

    if [ "$action" = checks ]; then
      pr="$(get "pulls/$n")" || exit 1
      state="$(ci_state "$(printf '%s' "$pr" | jq -r '.head.sha')")" || exit 1
      echo "$state"
      case "$state" in verde) exit 0 ;; pendiente*) exit 3 ;; *) exit 1 ;; esac
    fi

    [ "$AUTONOMY" = auto ] || no "SDD_AUTONOMY=$AUTONOMY: el merge lo decide un humano."
    on_base_branch && no "estás en la rama base ($WORKTREE_BRANCH): un release nunca es automático."
    guard_config_changed && no "la rama cambia sdd-hooks.env, que es lo que define este permiso: lo mergea un humano."
    gate2_recorded_for_head || docs_only_diff \
      || no "no hay un GATE 2 automático que cubra ${head:0:12}. Corre gate2-auto.sh; si no lo registra, decide un humano."

    deadline=$(( $(date +%s) + mins * 60 ))
    while :; do
      pr="$(get "pulls/$n")" || exit 1
      base="$(printf '%s' "$pr" | jq -r '.base.ref // ""')"
      [ "$base" = "$BASE_BRANCH" ] || no "el PR #$n va a '$base', no a '$BASE_BRANCH': lo mergea un humano."
      [ "$(printf '%s' "$pr" | jq -r '.state // ""')" = open ] || no "el PR #$n no está abierto."
      [ "$(printf '%s' "$pr" | jq -r '.draft')" = false ] || no "el PR #$n es un borrador."
      psha="$(printf '%s' "$pr" | jq -r '.head.sha // ""')"
      [ "$psha" = "$head" ] || no "el head del PR #$n (${psha:0:12}) no es el HEAD local (${head:0:12}): falta un push o alguien empujó otro commit."
      state="$(ci_state "$head")" || exit 1
      case "$state" in
        verde) break ;;
        rojo*) no "CI en $state." ;;
        *) [ "$(date +%s)" -lt "$deadline" ] || { echo "CI $state." >&2; exit 3; }
           sleep 20 ;;
      esac
    done
    out="$(gh api -X PUT "repos/$slug/pulls/$n/merge" -f "merge_method=$method" -f "sha=$head")" \
      || no "GitHub rechazó el merge (conflicto, protección de rama o el head cambió)."
    [ "$(printf '%s' "$out" | jq -r '.merged' 2>/dev/null)" = true ] || no "GitHub no confirmó el merge."
    printf 'PR #%s mergeado a %s: %s\n' "$n" "$BASE_BRANCH" "$(printf '%s' "$out" | jq -r '.sha')" ;;

  *) usage ;;
esac
