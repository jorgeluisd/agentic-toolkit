#!/usr/bin/env bash
# Reporte de sesión en archivo. No es un hook: lo corre la sesión cada vez que termina
# un tramo, llega a un gate o le hace una pregunta al humano, con el mismo reporte que
# muestra en el chat. Así un planner u otra sesión lo leen sin que el humano lo copie.
# Agrega al final de <SDD_REPORTS_DIR>/<AAAA-MM-DD>/reporte-<rol>.md un bloque con la
# hora, la rama y el sha; nunca reescribe lo anterior.
#
#   bash <plugin>/hooks/session-report.sh <rol> [archivo]   # sin archivo, lee stdin
#
# Sale 0 e imprime la ruta. Sale 1 si el reporte está vacío o trae un posible secreto
# o un dato personal (no escribe nada). Sale 2 si el rol o el archivo no son válidos.
. "$(dirname "$0")/common.sh"
SDD_RUN_DIR="$(pwd)"

role="${1:-}"
case "$role" in
  ""|-*|*[!a-z0-9-]*) echo "Uso: session-report.sh <rol> [archivo]. El rol va en minúsculas (producto, ops…)." >&2; exit 2 ;;
esac
[ "${#role}" -le 32 ] || { echo "El rol tiene más de 32 caracteres." >&2; exit 2; }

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

root="$(reports_root)"
day="$(date +%F)"
file="$root/$day/reporte-$role.md"
mkdir -p "$root/$day" || { echo "No se pudo crear $root/$day." >&2; exit 2; }
sha="$(git -C "${WORKTREE_DIR:-$PROJECT_DIR}" rev-parse --short=12 HEAD 2>/dev/null || echo sin-git)"
[ -f "$file" ] || printf '# Reportes de %s · %s\n' "$role" "$day" > "$file"
printf '\n## %s · %s · %s\n\n%s\n' "$(date '+%H:%M:%S %z')" "${WORKTREE_BRANCH:-sin-rama}" "$sha" "$body" >> "$file"

if git -C "$root/$day" rev-parse --show-toplevel >/dev/null 2>&1 &&
   ! git -C "$root/$day" check-ignore -q "$file"; then
  echo "Aviso: $file está dentro de un repositorio y git no lo ignora. Agrega la carpeta al .gitignore o usa una SDD_REPORTS_DIR fuera del repo." >&2
fi
printf '%s\n' "$file"
