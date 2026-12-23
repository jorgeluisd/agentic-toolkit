#!/usr/bin/env bash
# PreToolUse/herramientas de GitHub del agente (MCP o integradas) — los mismos guardrails
# de merge, rama base y deploy que pre-bash, para el camino que no pasa por la terminal.
. "$(dirname "$0")/common.sh"
read_input
tool="$(jq_get '.tool_name')"; tool="${tool##*__}"
branch="$(jq_get '.tool_input.branch')"; branch="${branch#refs/heads/}"

case "$tool" in
  merge_pull_request|*auto_merge*)
    if [ "$AUTONOMY" = auto ]; then
      deny "En modo auto el merge sale por pr-api.sh merge <n>, que comprueba la rama base, el GATE 2 y el CI. Esta herramienta no comprueba ninguno."
    else
      ask "GUARDRAIL MERGE: el merge lo decide un humano."
    fi ;;
  push_files|create_or_update_file|delete_file)
    case "$branch" in
      ""|main|master|"$BASE_BRANCH") ask "GUARDRAIL GIT: escritura directa en ${branch:-la rama por defecto}. El flujo es rama de feature → PR." ;;
    esac ;;
  *run_workflow*|*run_trigger*|*workflow_dispatch*)
    deploy_guard "lanzar un workflow de CI puede desplegar" ;;
esac
exit 0
