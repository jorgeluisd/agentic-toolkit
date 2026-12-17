#!/usr/bin/env bash
# Transcripción normalizada de los hooks que tocan el reporte de sesión cuando la carpeta
# NO es compartida (vacía, o dentro del repo): salida, stderr, código de salida y archivos.
# e2e.sh la compara con fixtures/reports-unshared.txt, capturada con los hooks de 2.9.0.
#
#   bash unshared-scenario.sh <carpeta de hooks>
set -u
HOOKS="$(cd "$1" && pwd)"
P="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/sdd-unshared.XXXXXX")" && pwd -P)"
trap 'rm -rf "$P"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null

norm(){ sed -E -e "s#$P#<tmp>#g" -e "s#$(git -C "$U" rev-parse HEAD)#<sha40>#g" -e "s#$(git -C "$U" rev-parse --short=12 HEAD)#<sha12>#g" \
  -e 's#[0-9]{4}-[0-9]{2}-[0-9]{2}#<dia>#g' -e 's#[0-9]{2}:[0-9]{2}:[0-9]{2} [+-][0-9]{4}#<hora>#g'; }
run(){ local label="$1" code; shift
  (cd "$U" && env -u SDD_REPORTS_DIR -u SDD_ARTIFACTS_DIR -u CLAUDE_PLUGIN_OPTION_REPORTS_DIR CLAUDE_PROJECT_DIR="$U" bash "$@") >"$P/out" 2>"$P/err" <"$P/in"; code=$?
  printf '== %s · sale %s\n' "$label" "$code"
  sed 's/^/out| /' "$P/out"; sed 's/^/err| /' "$P/err"; }
in_(){ printf '%b' "$1" > "$P/in"; }

scenario(){
  U="$P/repo-$1"; mkdir -p "$U/.agentic" "$U/docs/sdd/0001-x"
  git -C "$U" init -q -b feat/x .
  git -C "$U" config user.name "Dev Prueba"; git -C "$U" config user.email dev@example.com
  printf 'SDD_BASE_BRANCH=develop\nSDD_AUTONOMY=auto\nSDD_REPORTS_DIR=%s\n' "$2" > "$U/.agentic/sdd-hooks.env"
  printf '.agentic/\n' > "$U/.gitignore"
  git -C "$U" add -A; git -C "$U" commit -qm "chore: init"; git -C "$U" branch develop
  printf '0001-x' > "$U/.git/sdd-current"; printf 'full' > "$U/docs/sdd/0001-x/.level"
  printf '# x\n\n## Log\nL1 pedido\n' > "$U/docs/sdd/0001-x/feature.md"
  printf '\n#### SDD_REPORTS_DIR=%s\n' "${2:-(vacía)}"
  {
    in_ 'x'; run "--handoff sin reportes" "$HOOKS/session-report.sh" --handoff
    for p in 'implementa el alta' 'hola, seguimos'; do
      in_ "{\"prompt\":\"$p\",\"cwd\":\"$U\"}"; run "mensaje sin reporte del día: $p" "$HOOKS/user-prompt.sh"; done
    printf 'GATE 1 · APROBADO\n' > "$U/docs/sdd/0001-x/gates.md"
    in_ "{\"tool_name\":\"Write\",\"cwd\":\"$U\",\"tool_input\":{\"file_path\":\"$U/docs/sdd/0001-x/gates.md\",\"content\":\"GATE 1\"}}"
    run "escribir gates.md sin reporte del día" "$HOOKS/post-file.sh"
    in_ ''; run "gate2-auto sin reporte del día" "$HOOKS/gate2-auto.sh"
    in_ 'Tramo.\n\n### Consulta a ops\n1. Sin id.\n- **otro-C1** · Prefijo ajeno.\n\n### Handoff\nSigue T2.\n'
    run "reporte con consultas" "$HOOKS/session-report.sh" producto
    in_ 'Visto 9f8e7d6c5b4a.\n\n### Respuesta a ops\n- **ops-C9** · No existe.\n'; run "segundo reporte" "$HOOKS/session-report.sh" producto
    in_ '  '; run "reporte vacío" "$HOOKS/session-report.sh" producto
    in_ 'AKIAABCDEFGHIJKLMNOP'; run "secreto" "$HOOKS/session-report.sh" producto
    in_ 'x'; run "rol inválido" "$HOOKS/session-report.sh" Producto
    run "--handoff" "$HOOKS/session-report.sh" --handoff
    echo "== archivos"; (cd "$U" && { find .agentic docs -type f; find .git -name 'sdd*'; } | sort)
    echo "== reporte"; cat "$U"/.agentic/reports*/*/reporte-producto.md
  } | norm
}
scenario vacia ""
scenario dentro ".agentic/reports-propios"
