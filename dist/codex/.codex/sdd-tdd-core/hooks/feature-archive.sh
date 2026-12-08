#!/usr/bin/env bash
# Archivado de feature.md en una SDD de varios PR. No es un hook: lo corre el archiver
# después del merge de cada PR, desde el worktree de la feature. Mueve lo cerrado del
# PR <n> —la subsección `### PR <n>` de '## Tasks' y la de '## Apply' o '## Notas de
# apply', si existe— a feature-archive-PR<n>.md, y deja en '## Tasks' un resumen de una
# línea. Es el mismo criterio que la rotación de 05-apply-progress.md: lo que ya se
# entregó sale del documento que cada sesión relee, sin perderse.
#
#   bash <plugin>/hooks/feature-archive.sh <n> [<ref del merge>]
#
# La ref del merge (sha, rama o tag) se resuelve con git rev-parse: el sha del resumen
# nunca se escribe a mano. Sale 0 e imprime la ruta del archivo. Sale 1 si el PR tiene
# tareas abiertas, no tiene subsección o ya se archivó. Sale 2 si el uso no es válido o
# no hay feature activa.
. "$(dirname "$0")/common.sh"
SDD_RUN_DIR="$(pwd)"

n="${1:-}"
case "$n" in ""|*[!0-9]*) echo "Uso: feature-archive.sh <n del PR> [<ref del merge>]." >&2; exit 2 ;; esac
feature="$(active_feature)" || { echo "No hay feature activa en este worktree." >&2; exit 2; }
dir="$ARTIFACTS_ROOT/$feature"
f="$dir/feature.md"
[ -f "$f" ] || { echo "No existe $feature/feature.md." >&2; exit 2; }
wt="${WORKTREE_DIR:-$PROJECT_DIR}"

merge=""
if [ -n "${2:-}" ]; then
  merge="$(git -C "$wt" rev-parse -q --verify "$2^{commit}" 2>/dev/null)" \
    || { echo "$2 no es un commit de este repositorio. El sha sale de git rev-parse o de la API (gh pr view --json mergeCommit), nunca a mano; si es de un merge remoto, haz git fetch antes." >&2; exit 2; }
fi

out="$dir/feature-archive-PR$n.md"
[ -e "$out" ] && { echo "Ya existe $feature/feature-archive-PR$n.md: el PR $n ya se archivó." >&2; exit 1; }

tasks="$(pr_tasks "$f" "$n")"
ids="$(printf '%s\n' "$tasks" | sed -nE 's/^[[:space:]]*- \[[ xX]\][[:space:]]*\**(T[0-9]+).*/\1/p')"
[ -n "$ids" ] || { echo "feature.md no tiene la subsección '### PR $n' con tareas en '## Tasks'." >&2; exit 1; }
open_t="$(printf '%s\n' "$tasks" | sed -nE 's/^[[:space:]]*- \[ \][[:space:]]*\**(T[0-9]+).*/\1/p' | tr '\n' ' ')"
[ -z "$open_t" ] || { echo "El PR $n tiene tareas abiertas: ${open_t% }. Se archiva después del merge, con todo cerrado." >&2; exit 1; }

count="$(printf '%s\n' "$ids" | grep -c .)"
first="$(printf '%s\n' "$ids" | head -n 1)"; last="$(printf '%s\n' "$ids" | tail -n 1)"
range="$first"; [ "$count" -gt 1 ] && range="$first…$last"
lastsha="$(printf '%s\n' "$tasks" | grep -E '^[[:space:]]*- \[[xX]\]' | tail -n 1 \
  | grep -Eo '(^|[^0-9a-f])[0-9a-f]{7,40}([^0-9a-f]|$)' | tail -n 1 | tr -cd '0-9a-f')"
summary="- PR $n · archivado: $range ($count tareas)${lastsha:+ · último commit $lastsha}${merge:+ · merge ${merge:0:12}} · detalle en feature-archive-PR$n.md"

body="$(mktemp "${TMPDIR:-/tmp}/sdd-archive.XXXXXX")"; rest="$(mktemp "${TMPDIR:-/tmp}/sdd-archive.XXXXXX")"
trap 'rm -f "$body" "$rest"' EXIT
awk -v n="$n" -v sum="$summary" -v arch="$body" '
  function in_sec(s, name) { return s == "## " name || index(s, "## " name " ") == 1 }
  /^## / { sec = $0; divert = 0; print; next }
  /^### / {
    divert = 0
    if ($0 ~ ("^###[[:space:]]+PR[[:space:]]*" n "([^0-9]|$)") && (in_sec(sec, "Tasks") || in_sec(sec, "Apply") || in_sec(sec, "Notas de apply"))) {
      divert = 1
      if (!(sec in seen)) { if (length(seen_any)) print "" > arch; print sec > arch; print "" > arch; seen[sec] = 1; seen_any = 1 }
      print > arch
      if (in_sec(sec, "Tasks")) { print sum; print "" }
      next
    }
  }
  divert { print > arch; next }
  { print }' "$f" > "$rest" || { echo "No pude reescribir feature.md." >&2; exit 2; }

{
  printf '# %s · PR %s archivado\n\n' "$feature" "$n"
  printf 'Archivado el %s desde feature.md%s. Lo vigente sigue en feature.md.\n\n' "$(date +%F)" "${merge:+ · merge $merge}"
  cat "$body"
} > "$out"
cat "$rest" > "$f"
printf '%s\n' "$out"
