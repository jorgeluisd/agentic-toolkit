#!/usr/bin/env bash
# PostToolUse/Edit|Write|MultiEdit — datos personales en artefactos, secretos en
# cualquier archivo, campo de tenant en DTOs, migraciones destructivas.
# Devuelve {"decision":"block"} con la razón para que el agente corrija.
. "$(dirname "$0")/common.sh"
read_input
path="$(jq_get '.tool_input.file_path')"
[ -z "$path" ] || [ ! -f "$path" ] && exit 0
rel="${path#$PROJECT_DIR/}"
problems=""

# 1) Secretos en cualquier archivo escrito (excepto los de ejemplo).
if ! printf '%s' "$rel" | grep -Eq '\.env\.(example|sample|template)$|tdd-evidence\.log$'; then
  hit="$(grep -EnoI "$SECRET_RE" "$path" 2>/dev/null | head -n 3)"
  [ -n "$hit" ] && problems="$problems
- Posible secreto en $rel: $(printf '%s' "$hit" | cut -c1-80 | tr '\n' ';'). Los secretos van en variables de entorno, nunca en archivos versionados."
fi

# 2) Datos personales en artefactos del proceso, docs, fixtures y tests.
if printf '%s' "$rel" | grep -Eq '^docs/|/docs/|fixtures?/|seeds?/|\.(spec|test|integration\.spec|e2e-spec)\.ts$|\.md$'; then
  emails="$(grep -EoI "$EMAIL_RE" "$path" 2>/dev/null | grep -Ev "$EXAMPLE_EMAIL_RE" | sort -u | head -n 3)"
  [ -n "$emails" ] && problems="$problems
- Emails que no parecen sintéticos en $rel: $(printf '%s' "$emails" | tr '\n' ' '). Usa dominios example.com/test.local."
  phones="$(grep -EoI "$PHONE_RE" "$path" 2>/dev/null | grep -Ev "$SYNTH_PHONE_RE" | sort -u | head -n 3)"
  [ -n "$phones" ] && problems="$problems
- Teléfonos en formato internacional en $rel: $(printf '%s' "$phones" | tr '\n' ' '). Si son reales, reemplázalos por números sintéticos (por ejemplo +10000000001)."
fi

# 3) Campo de tenant en DTOs / contratos de entrada.
if [ -n "$TENANT_FIELD" ] && printf '%s' "$rel" | grep -Eq '(presentation/.*(dto|schema)|contracts/).*\.ts$'; then
  if grep -Eq "\b$TENANT_FIELD\b" "$path" 2>/dev/null; then
    problems="$problems
- $rel declara el campo de tenant '$TENANT_FIELD'. El tenant viene del contexto de auth, nunca del body/DTO."
  fi
fi

# 4) Migraciones destructivas o sin aislamiento.
if printf '%s' "$rel" | grep -Eq '(migrations?|drizzle|database/migrations|alembic/versions)/.*\.(sql|php|py|ts|js)$'; then
  up="$(tr '[:lower:]' '[:upper:]' < "$path")"
  printf '%s' "$up" | grep -Eq 'DROP[[:space:]]+(TABLE|COLUMN)|ALTER[[:space:]]+COLUMN[[:space:]]+[^;]*[[:space:]]TYPE[[:space:]]|TRUNCATE[[:space:]]|DROPCOLUMN\(|DROPIFEXISTS\(|->DROP\(|OP\.DROP_(TABLE|COLUMN)' && problems="$problems
- Migración destructiva en $rel (DROP/ALTER TYPE/TRUNCATE). Requiere plan de migración expand/contract aprobado en GATE 1."
  printf '%s' "$up" | grep -Eq 'SET[[:space:]]+NOT[[:space:]]+NULL' && ! printf '%s' "$up" | grep -Eq 'DEFAULT|NOT[[:space:]]+VALID|VALIDATE[[:space:]]+CONSTRAINT' && problems="$problems
- SET NOT NULL sin DEFAULT ni CHECK NOT VALID en $rel: bloquea la tabla y falla con filas existentes."
  if [ -n "$TENANT_FIELD" ] && printf '%s' "$up" | grep -Eq 'CREATE[[:space:]]+TABLE' && grep -Eiq "\b$TENANT_FIELD\b" "$path" && ! printf '%s' "$up" | grep -Eq 'FORCE[[:space:]]+ROW[[:space:]]+LEVEL[[:space:]]+SECURITY'; then
    problems="$problems
- Tabla nueva con columna de tenant sin FORCE ROW LEVEL SECURITY en la misma migración ($rel)."
  fi
  printf '%s' "$up" | grep -Eq 'SECURITY[[:space:]]+DEFINER' && ! printf '%s' "$up" | grep -Eq 'SET[[:space:]]+SEARCH_PATH' && problems="$problems
- Función SECURITY DEFINER sin SET search_path fijo en $rel."
  printf '%s' "$up" | grep -Eq 'GRANT[[:space:]]+(ALL|SELECT|INSERT|UPDATE|DELETE)[^;]*TO[[:space:]]+(ANON|PUBLIC)' && problems="$problems
- GRANT de tabla a anon/PUBLIC en $rel. Solo EXECUTE sobre funciones explícitas."
fi

# 5) Sha escritos en artefactos del pipeline que no son commits del repositorio. Solo se
#    mira lo que esta escritura agregó (content / new_string), no el archivo entero. Es
#    un aviso, no un bloqueo: un sha de un PR remoto puede faltar hasta el próximo fetch.
warn=""
case "$path" in
  "$ARTIFACTS_ROOT"/*)
    case "$path" in *tdd-evidence.log) ;; *)
      added="$(printf '%s' "$INPUT" | jq -r '[.tool_input.content, .tool_input.new_string, (.tool_input.edits[]?.new_string)] | map(select(. != null)) | join("\n")' 2>/dev/null)"
      sdd_worktree
      bad="$(printf '%s' "$added" | unknown_shas "${WORKTREE_DIR:-$PROJECT_DIR}" | tr '\n' ' ')"
      [ -n "$bad" ] && warn="AVISO sha: $rel nombra sha que no son commits de este repositorio: ${bad% }. Todo sha que escribe un agente sale de git rev-parse o de la API (gh pr view --json headRefOid,mergeCommit), nunca a mano. Si es de un PR remoto, haz git fetch y vuelve a comprobarlo; si está mal, corrígelo." ;;
    esac ;;
esac

# 6) Un gate registrado sin reporte del día (solo con carpeta compartida). El reporte lo
#    escribe la sesión desde su cwd, así que la marca se busca ahí y no junto al archivo.
case "$path" in
  "$ARTIFACTS_ROOT"/*/gates.md)
    cwd="$(jq_get '.cwd')"
    if [ -n "$cwd" ] && git -C "$cwd" rev-parse --git-dir >/dev/null 2>&1; then SDD_RUN_DIR="$cwd"; _SDD_WT_DONE=0; fi
    due="$(report_due "se escribió $rel")" && warn="${warn:+$warn

}$due" ;;
esac

if [ -n "$problems" ]; then
  block_post "GUARDRAIL post-escritura:$problems${warn:+

$warn}"
elif [ -n "$warn" ]; then
  printf '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":%s}}\n' "$(printf '%s' "$warn" | jq -Rs .)"
fi
exit 0
