#!/usr/bin/env bash
# Reporte de sesión en archivo. No es un hook: lo corre la sesión cada vez que termina
# un tramo, llega a un gate o le hace una pregunta al humano, con el mismo reporte que
# muestra en el chat. Así un planner u otra sesión lo leen sin que el humano lo copie.
# Agrega al final de <SDD_REPORTS_DIR>/<AAAA-MM-DD>/reporte-<rol>.md un bloque con la
# hora, la rama y el sha; nunca reescribe lo anterior.
#
#   bash <plugin>/hooks/session-report.sh <rol> [archivo]   # sin archivo, lee stdin
#   bash <plugin>/hooks/session-report.sh --handoff [<rol>]
#
# Sale 0 e imprime la ruta. Sale 1 si el reporte está vacío o trae un posible secreto
# o un dato personal (no escribe nada). Sale 2 si el rol o el archivo no son válidos.
# Un sha que no es un commit del repositorio no frena el reporte: se escribe y se avisa
# por stderr (los sha salen de git rev-parse o de la API, nunca a mano).
#
# --handoff imprime solo la última sección «Handoff» (un encabezado que empieza con
# Handoff, hasta el encabezado siguiente de su nivel o el bloque siguiente) del reporte
# del día, o del último día que tenga una. Es lo que lee una sesión al arrancar, en vez
# de abrir el archivo entero. Sin rol, mira todos los reportes del día, el más reciente
# primero. Sale 1 si no hay ningún Handoff.
. "$(dirname "$0")/common.sh"
SDD_RUN_DIR="$(pwd)"

valid_role() {
  case "$1" in ""|-*|*[!a-z0-9-]*) return 1 ;; esac
  [ "${#1}" -le 32 ]
}

# last_handoff <archivo>: la última sección Handoff del archivo, o nada.
last_handoff() {
  awk '
    /^## [0-9][0-9]:[0-9][0-9]:[0-9][0-9] / { on = 0; next }
    /^#+[[:space:]]/ {
      lvl = match($0, /[^#]/) - 1
      t = substr($0, lvl + 1); sub(/^[[:space:]]*[*_]*/, "", t)
      if (tolower(substr(t, 1, 7)) == "handoff") { buf = $0; hl = lvl; on = 1; next }
      if (on && lvl <= hl) on = 0
    }
    on { buf = buf "\n" $0 }
    END { if (buf != "") print buf }' "$1" 2>/dev/null
}

if [ "${1:-}" = --handoff ]; then
  role="${2:-}"
  [ -z "$role" ] || valid_role "$role" || { echo "Uso: session-report.sh --handoff [<rol>]. El rol va en minúsculas." >&2; exit 2; }
  sdd_worktree
  root="$(reports_root)"
  [ -d "$root" ] || { echo "No hay reportes en $root." >&2; exit 1; }
  for day in $(ls -1 "$root" 2>/dev/null | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' | sort -r); do
    if [ -n "$role" ]; then files="$root/$day/reporte-$role.md"
    else files="$(ls -1t "$root/$day"/reporte-*.md 2>/dev/null)"; fi
    for file in $files; do
      [ -f "$file" ] || continue
      h="$(last_handoff "$file")"
      [ -n "$h" ] && { printf '%s\n' "$h" | sed -e :a -e '/^[[:space:]]*$/{$d;N;ba' -e '}'; exit 0; }
    done
  done
  echo "No hay ninguna sección «Handoff» en los reportes${role:+ de $role} de $root." >&2; exit 1
fi

role="${1:-}"
valid_role "$role" || { echo "Uso: session-report.sh <rol> [archivo] | --handoff [<rol>]. El rol va en minúsculas (producto, ops…), hasta 32 caracteres." >&2; exit 2; }

if [ -n "${2:-}" ]; then
  [ -f "$2" ] || { echo "No existe el archivo $2." >&2; exit 2; }
  body="$(cat "$2")"
else
  body="$(cat)"
fi
[ -n "$(printf '%s' "$body" | tr -d '[:space:]')" ] || { echo "Reporte vacío: no se escribe nada." >&2; exit 1; }

if printf '%s' "$body" | grep -Eq "$SECRET_RE"; then
  echo "El reporte trae un posible secreto: no se escribe. Quítalo y vuelve a correrlo." >&2; exit 1
fi
if printf '%s' "$body" | grep -Eq "$PHONE_RE"; then
  echo "El reporte trae un teléfono: no se escribe. Los datos personales no van en los reportes." >&2; exit 1
fi
sdd_worktree
own="$(git -C "${WORKTREE_DIR:-$PROJECT_DIR}" config user.email 2>/dev/null)"
mails="$(printf '%s' "$body" | grep -Eo "$EMAIL_RE" | grep -Eiv "$EXAMPLE_EMAIL_RE" | grep -Fxv -- "${own:-@}" || true)"
if [ -n "$mails" ]; then
  echo "El reporte trae un correo que no es de ejemplo ni la identidad del repo: no se escribe." >&2; exit 1
fi

bad="$(printf '%s' "$body" | unknown_shas "${WORKTREE_DIR:-$PROJECT_DIR}" | tr '\n' ' ')"
[ -z "$bad" ] || echo "Aviso: estos sha no son commits de este repositorio: ${bad% }. Los sha salen de git rev-parse o de la API, nunca a mano; si son de un PR remoto, haz git fetch y revisa." >&2

root="$(reports_root)"
day="$(date +%F)"
now="$(date '+%H:%M:%S %z')"
file="$root/$day/reporte-$role.md"
mkdir -p "$root/$day" || { echo "No se pudo crear $root/$day." >&2; exit 2; }
sha="$(git -C "${WORKTREE_DIR:-$PROJECT_DIR}" rev-parse --short=12 HEAD 2>/dev/null || echo sin-git)"
[ -f "$file" ] || printf '# Reportes de %s · %s\n' "$role" "$day" > "$file"
printf '\n## %s · %s · %s\n\n%s\n' "$now" "${WORKTREE_BRANCH:-sin-rama}" "$sha" "$body" >> "$file"
reports_shared && report_mark "$role" "$day" "${now%% *}"

if git -C "$root/$day" rev-parse --show-toplevel >/dev/null 2>&1 &&
   ! git -C "$root/$day" check-ignore -q "$file"; then
  echo "Aviso: $file está dentro de un repositorio y git no lo ignora. Agrega la carpeta al .gitignore o usa una SDD_REPORTS_DIR fuera del repo." >&2
fi
printf '%s\n' "$file"
