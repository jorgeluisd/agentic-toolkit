#!/usr/bin/env bash
# PreToolUse/Bash — guardrails de producción y de git.
# Devuelve "ask" para acciones que requieren un humano, "deny" para las prohibidas,
# y nada (permite) en el resto.
. "$(dirname "$0")/common.sh"
read_input
cmd="$(jq_get '.tool_input.command')"
[ -z "$cmd" ] && exit 0
# Los guardrails miran el CÓDIGO, no el dato. El cuerpo de un heredoc se escribe en
# un archivo o se manda por stdin: un doc que lista `git commit --no-verify` entre las
# acciones prohibidas no ejecuta ningún git, y mirando el comando crudo se denegaba
# igual (lo mismo con un marcador de producción citado en una spec). `shell_code`
# conserva el cuerpo cuando alimenta a un intérprete de shell, que sí lo ejecuta.
# La única excepción es la atribución de IA: ahí el cuerpo del heredoc PUEDE ser el
# mensaje del commit (`git commit -F - <<'EOF'`), y de eso se ocupa `commit_message`
# sobre el comando entero.
code="$(shell_code "$cmd")"
lc="$(printf '%s' "$code" | tr '[:upper:]' '[:lower:]')"

# 0) Conciliar las corridas que no recibieron ningún evento. Solo las vencidas: una
# llamada en paralelo puede seguir corriendo y su evento todavía no llegó (common.sh).
flush_pending_test

# El texto entre comillas es dato (el cuerpo de un PR, un -m), no un flag ni un comando.
unq="$(printf '%s' "$lc" | sed -E "s/\"[^\"]*\"/\"\"/g; s/'[^']*'/''/g")"

# 0b) Despliegues (SDD_DEPLOY_GUARD), antes que el guardrail de producción porque deny
# manda sobre ask. Lo citado cuenta solo si lo ejecuta un intérprete (bash -c, eval).
if [ -n "$DEPLOY_GUARD" ]; then
  dep="$unq"
  printf '%s' "$lc" | grep -Eq '(^|[^a-z])(ba|z)?sh[[:space:]]+-[a-z]*c|(^|[^a-z])eval[[:space:]]' && dep="$lc"
  _b="(^|[[:space:];&|(/\"'])"; _o='[[:space:]]([^;&|]*[[:space:]])?'; _e="([[:space:];&|)\"':]|\$)"
  if printf '%s' "$dep" | grep -Eq "${_b}(aws-)?cdk(@[^[:space:]]+)?${_o}(deploy|destroy|bootstrap|watch|import|migrate|rollback|gc)${_e}\
|${_b}sam${_o}(deploy|sync|delete)${_e}\
|${_b}(terraform|tofu|terragrunt)${_o}(apply|destroy|import)${_e}\
|${_b}pulumi${_o}(up|update|destroy|import)${_e}\
|${_b}(serverless|sls)${_o}(deploy|remove)${_e}\
|${_b}aws${_o}cloudformation${_o}(deploy|(create|update|delete|execute)-[a-z-]+)${_e}\
|${_b}aws${_o}[a-z0-9-]+${_o}(create|update|delete|put|publish|modify|run|start|stop|terminate|attach|detach)-[a-z-]+${_e}\
|${_b}aws${_o}s3${_o}(sync|cp|mv|rm|mb|rb)${_e}\
|${_b}(make|task|just)${_o}deploy${_e}\
|${_b}(pnpm|npm|yarn|bun)${_o}run[[:space:]]+deploy${_e}\
|${_b}gh${_o}workflow${_o}run${_e}\
|(gh[[:space:]]+api|api\.github\.com).*/(dispatches|pending_deployments)${_e}"; then
    deploy_guard "este comando despliega o cambia infraestructura"; exit 0
  fi
fi

# 1) Producción: marcadores del proyecto (userConfig) + patrones genéricos.
prod=0
if [ -n "$PROD_MARKERS" ] && printf '%s' "$code" | grep -Eq "$PROD_MARKERS"; then prod=1; fi
if printf '%s' "$lc" | grep -Eq '(^|[[:space:];&|])(fly(ctl)?|vercel|railway|gcloud|eb|heroku)[[:space:]]+deploy|vercel[[:space:]].*--prod|supabase[[:space:]]+(db[[:space:]]+(push|reset)|link)|drizzle-kit[[:space:]]+(push|migrate)|db:(push|migrate|reset)|prisma[[:space:]]+(db[[:space:]]+push|migrate[[:space:]]+deploy)|artisan[[:space:]]+migrate(:fresh|:refresh|:reset|:rollback)?|alembic[[:space:]]+(upgrade|downgrade)|manage\.py[[:space:]]+migrate|dotnet[[:space:]]+ef[[:space:]]+database[[:space:]]+update|kubectl[[:space:]]+(apply|delete|rollout)|terraform[[:space:]]+(apply|destroy)|flyctl?[[:space:]]+secrets|fly[[:space:]]+ssh'; then
  printf '%s' "$lc" | grep -Eq 'staging|preview|local|127\.0\.0\.1|localhost|docker' || prod=1
fi
if printf '%s' "$lc" | grep -Eq '(database_url|supabase_url|pg(host|user|password))=[^[:space:]]*(supabase\.co|amazonaws|neon\.tech|render\.com|railway\.app|fly\.dev|\.prod)'; then prod=1; fi
if [ "$prod" = 1 ]; then
  ask "GUARDRAIL PRODUCCIÓN: este comando parece actuar sobre un entorno de producción (marcador del proyecto o deploy/migración sin mención de staging/local). Solo un humano, nombrando explícitamente 'producción', autoriza esta acción. Aprueba únicamente si es intencional."
  exit 0
fi

# 1b) Almacenes de credenciales del usuario: ningún comando los nombra (ni cat, ni cp, ni grep).
if printf '%s' "$code" | grep -Eq "$CRED_STORE_RE"; then
  deny "Prohibido tocar almacenes de credenciales del usuario (~/.ssh, ~/.aws/credentials y cachés de sesión, tokens de gh, docker, kube, gnupg, gcloud) desde el agente."; exit 0
fi
if printf '%s' "$lc" | grep -Eq '(^|[[:space:];&|(])gh[[:space:]]+auth[[:space:]]+token'; then
  deny "Prohibido 'gh auth token': imprime el token de GitHub en el contexto del agente."; exit 0
fi

# 2) Git: prohibiciones duras.
if printf '%s' "$lc" | grep -Eq 'git[[:space:]]+push.*(--force([[:space:]]|$)|-f([[:space:]]|$))' && ! printf '%s' "$lc" | grep -q -- '--force-with-lease'; then
  deny "Prohibido git push --force. Usa --force-with-lease solo con confirmación humana explícita."; exit 0
fi
# Lo citado se descarta antes de buscar --no-verify. Si el flag mismo va entre comillas,
# igual es un flag.
if { printf '%s' "$unq" | grep -Eq 'git[[:space:]]+(commit|push)([^;&|]*)--no-verify'; } \
   || printf '%s' "$lc" | grep -Eq "git[[:space:]]+(commit|push)[^;&|]*[\"']--no-verify[\"']"; then
  deny "Prohibido --no-verify: los hooks de git son parte de los guardrails."; exit 0
fi
if printf '%s' "$lc" | grep -Eq "git[[:space:]]+push[[:space:]].*[[:space:]:+\"'](refs/heads/)?(main|master|$BASE_BRANCH)([[:space:]:\"']|$)"; then
  ask "GUARDRAIL GIT: push directo a una rama base (main/master/$BASE_BRANCH). El flujo es rama de feature → PR → merge humano. Aprueba solo si es un release autorizado."; exit 0
fi
# Merge o rebase que nombra una rama base: actualizar la rama de feature desde la base
# (`git rebase origin/develop` parado en feat/x) es rutina y pasa. Lo que se confirma es
# escribir SOBRE la base: estar parado en ella, o cambiarse a ella en el mismo comando.
if printf '%s' "$lc" | grep -Eq 'git[[:space:]]+(merge|rebase)[[:space:]]' && printf '%s' "$lc" | grep -Eq "(main|master|$BASE_BRANCH)"; then
  if on_base_branch || printf '%s' "$lc" | grep -Eq "git[[:space:]]+(checkout|switch)[[:space:]]+(main|master|$BASE_BRANCH)([[:space:]]|;|&|$)"; then
    ask "GUARDRAIL GIT: merge/rebase sobre una rama base. Confirma que es lo que quieres."; exit 0
  fi
fi

# 2a) Merge de PR. --admin salta la protección de rama: prohibido siempre. En modo auto
# el merge pasa solo si el GATE 2 quedó registrado para el HEAD exacto y no se está
# parado en la base (un release develop → main nunca es automático).
if printf '%s' "$lc" | grep -Eq '(^|[[:space:];&|])gh[[:space:]]+pr[[:space:]]+merge([[:space:]]|$)'; then
  if printf '%s' "$lc" | grep -Eq -- '--admin'; then
    deny "Prohibido gh pr merge --admin: salta la protección de rama."; exit 0
  fi
  if [ "$AUTONOMY" = auto ] && ! on_base_branch && gate2_recorded_for_head; then
    : # GATE 2 registrado para este sha: el merge sigue.
  elif [ "$AUTONOMY" = auto ] && ! on_base_branch && docs_only_diff; then
    : # PR que solo toca documentación permitida (SDD_DOCS_AUTO_PATHS): el merge sigue.
  else
    ask "GUARDRAIL MERGE: no hay un GATE 2 APROBADO registrado para el HEAD actual (o el modo es strict, o estás en la rama base). Corre gate2-auto.sh o decide el GATE 2 como humano."; exit 0
  fi
fi

# 2a') Lo mismo por la API de GitHub, que no pasa por git ni por `gh pr`. Un merge crudo no
# comprueba la rama base ni el CI: con el GATE 2 registrado se manda a pr-api.sh; sin él
# decide un humano. También escribir una rama base o tocar su protección.
if printf '%s' "$lc" | grep -Eq '(^|[[:space:];&|(])gh[[:space:]]+api[[:space:]]|api\.github\.com'; then
  if printf '%s' "$lc" | grep -Eq "/pulls/[^/[:space:]]+/merge([[:space:]\"']|$)|repos/[^[:space:]]+/merges([[:space:]\"']|$)|mergepullrequest|enablepullrequestautomerge"; then
    if [ "$AUTONOMY" = auto ] && ! on_base_branch && gate2_recorded_for_head; then
      deny "El merge sale por pr-api.sh merge <n>: comprueba la rama base, el GATE 2 y el CI, y ata el merge al sha."; exit 0
    fi
    ask "GUARDRAIL MERGE: merge por la API sin un GATE 2 que cubra el HEAD. Decide un humano."; exit 0
  fi
  if printf '%s' "$lc" | grep -Eq '(-x|--method|--request)[[:space:]=]*["'"'"']?(put|patch|post|delete)' \
    && printf '%s' "$lc" | grep -Eq "/contents/|/git/refs/heads/(main|master|$BASE_BRANCH)([[:space:]\"']|$)|/rulesets|/branches/[^[:space:]]+/protection"; then
    ask "GUARDRAIL GIT: escritura por la API sobre archivos, una rama base o su protección. El flujo es rama de feature → PR."; exit 0
  fi
fi
if printf '%s' "$lc" | grep -Eq 'git[[:space:]]+(reset[[:space:]]+--hard|clean[[:space:]]+-[a-z]*f|branch[[:space:]]+-D|checkout[[:space:]]+--[[:space:]]+\.|restore[[:space:]]+\.)'; then
  ask "GUARDRAIL GIT: comando destructivo sobre el árbol de trabajo o ramas. Confirma."; exit 0
fi
if printf '%s' "$lc" | grep -Eq 'git[[:space:]]+commit' && commit_message "$cmd" | grep -Eiq "$AI_TRAILER_RE"; then
  deny "El mensaje de commit contiene atribución de IA (co-author/session/generated). Convención: sin trailers ni menciones de IA. Reescribe el mensaje."; exit 0
fi
if printf '%s' "$lc" | grep -Eq 'git[[:space:]]+commit' && printf '%s' "$lc" | grep -Eq '(-a[[:space:]]|--all|-am[[:space:]])' ; then
  ask "git commit -a incluye todo lo modificado sin revisar el stage (riesgo de versionar .env o artefactos). Confirma o usa git add explícito."; exit 0
fi

# 2b) Evidencia TDD: la salida de una corrida de tests no se filtra con pipes.
if is_test_run "$cmd" && printf '%s' "$lc" | grep -Eq '\|[[:space:]]*(tail|head|grep|egrep|rg|cut|sed|awk|wc|less|more)([[:space:]]|$)'; then
  deny "No filtres la salida de una corrida de tests (| tail/head/grep): el hook de evidencia necesita el resumen completo del runner. Acota con el filtro del propio runner (-t, --reporter=dot, ruta del archivo) y corre el comando sin pipe."; exit 0
fi

# 3) Instalación y sistema.
if [ "$PNPM_PROJECT" = 1 ] && printf '%s' "$lc" | grep -Eq '(^|[[:space:];&|])(npm|yarn)[[:space:]]+(install|add|i|ci|run|exec)'; then
  deny "Este proyecto usa pnpm (hay pnpm-lock.yaml). Usa pnpm."; exit 0
fi
if printf '%s' "$lc" | grep -Eq '(--unsafe-perm|dangerouslyallowallbuilds|strict-dep-builds=false|--ignore-platform-reqs|--no-verify-signatures)'; then
  deny "Aprobación masiva o relajación de verificaciones de instalación prohibida. Aprueba paquete por paquete con OK humano."; exit 0
fi
if printf '%s' "$lc" | grep -Eq '(^|[[:space:];&|])rm[[:space:]]+-[a-z]*r[a-z]*f?[[:space:]]+(/|~|\$home|\.\.|\*)'; then
  ask "rm -rf sobre una ruta amplia. Confirma."; exit 0
fi
if printf '%s' "$lc" | grep -Eq '(^|[[:space:];&|])(cat|less|more|head|tail|bat|code|vim|nano|open)[[:space:]].*\.env($|\.[a-z.]+)' && ! printf '%s' "$lc" | grep -Eq '\.env\.example|sdd-hooks\.env'; then
  deny "Prohibido leer archivos .env* (solo .env.example). Los secretos no entran al contexto del agente."; exit 0
fi

# 4) El comando se permite y va a correr. Si es una corrida de tests se deja marcada
# por tool_use_id: post-bash la limpia con el resultado (PostToolUse o
# PostToolUseFailure), y si no llega ningún evento es el único registro que queda.
# Va al final a propósito — una rama ask/deny sale antes y no marca nada, así un
# comando que el humano rechaza no deja evidencia de una corrida que nunca ocurrió.
is_test_run "$cmd" && mark_pending_test "$cmd" "$(jq_get '.tool_use_id')"
exit 0
