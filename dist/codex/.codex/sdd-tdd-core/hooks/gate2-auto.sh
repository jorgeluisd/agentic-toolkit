#!/usr/bin/env bash
# GATE 2 automático (SDD_AUTONOMY=auto). No es un hook: lo corre el orquestador desde
# la raíz del worktree cuando el verifier, el code-reviewer y el security-reviewer
# terminaron. Comprueba contra los artefactos y el diff lo que una máquina puede
# comprobar; si todo pasa, registra en gates.md un GATE 2 APROBADO atado al HEAD
# exacto, que es lo que pre-bash exige para dejar pasar `gh pr merge`.
#
#   bash <plugin>/hooks/gate2-auto.sh
#   SDD_PR=<n> bash <plugin>/hooks/gate2-auto.sh   # SDD en varios PR, si la rama no lo dice
#
# En una SDD de varios PR (`### PR <n>` en '## Tasks' de feature.md) solo cuenta lo del
# PR en curso: su sección en 06-verify, 07-review y 07-security, sus T# y las S# que citan.
#
# Sale 0 y registra si el gate es automático. Sale 1 con la lista de motivos si el
# GATE 2 lo tiene que decidir un humano. Sale 2 si no aplica (modo strict, sin
# feature activa, en la rama base).
. "$(dirname "$0")/common.sh"

if [ "$AUTONOMY" != auto ]; then
  echo "GATE 2 automático desactivado (SDD_AUTONOMY=$AUTONOMY): el GATE 2 es humano."; exit 2
fi
feature="$(active_feature)" || { echo "No hay feature activa en este worktree."; exit 2; }
if on_base_branch; then
  echo "Estás en la rama base ($WORKTREE_BRANCH): un merge o release desde la base nunca es automático."; exit 2
fi

due="$(report_due "la sesión llegó al GATE 2")" && echo "$due" >&2

dir="$ARTIFACTS_ROOT/$feature"
wt="${WORKTREE_DIR:-$PROJECT_DIR}"
head="$(git -C "$wt" rev-parse HEAD 2>/dev/null)"
level=full
[ -f "$dir/.level" ] && level="$(tr -d '[:space:]' < "$dir/.level")"
reasons=""
why() { reasons="${reasons}- $1
"; }

# SDD en varios PR: cada artefacto de revisión se lee solo en la sección del PR en curso
# (current_pr), y de feature.md solo cuentan las T# de ese PR y las S# que citan.
layout="$(feature_layout "$dir")"
pr=""
[ "$layout" = lite ] && pr="$(current_pr "$dir")" || pr=""
scope() { if [ -n "$pr" ]; then pr_region "$1" "$pr"; else cat "$1" 2>/dev/null; fi; }
of_pr="${pr:+ en la sección del PR $pr}"

# 1) verifier: PASS sobre este mismo sha (el último pase de la sección).
v="$dir/06-verify.md"
vtxt=""
if [ ! -f "$v" ]; then why "falta 06-verify.md"
else
  vtxt="$(scope "$v" | fail_free)"
  if [ -z "$vtxt" ]; then why "06-verify.md no tiene sección del PR $pr"
  else
    printf '%s\n' "$vtxt" | grep -E '^RESUMEN:' | tail -n 1 | grep -Eq '^RESUMEN:[[:space:]]*PASS' \
      || why "06-verify.md no está en PASS$of_pr"
    vsha="$(printf '%s\n' "$vtxt" | sed -nE 's/^sha verificado:[[:space:]]*`?([0-9a-f]{7,40}).*/\1/p' | tail -n 1)"
    case "$head" in "$vsha"*) [ -n "$vsha" ] || why "06-verify.md no declara el sha verificado$of_pr" ;;
      *) why "el sha verificado$of_pr (${vsha:-ninguno}) no es el HEAD actual (${head:0:12}): hay commits sin verificar" ;; esac
  fi
fi

# 2) code-reviewer: el último veredicto de la sección es APROBADO (sin hallazgos altos).
r="$dir/07-review.md"
if [ ! -f "$r" ]; then why "falta 07-review.md"
else
  scope "$r" | grep -Ei 'veredicto:' | tail -n 1 | grep -Eiq 'veredicto:[[:space:]]*\**APROBADO' \
    || why "07-review.md no está APROBADO$of_pr"
fi

# 3) security-reviewer, si corrió (en este PR): sin críticos ni altos y riesgo residual
#    aceptable. El conteo va entre paréntesis, posicional (0/0/1/2) o con etiquetas
#    (crítico 0 / alto 0 / medio 1 / bajo 2): cuentan las dos primeras partes.
s="$dir/07-security.md"
sec_ran=""
if [ -f "$s" ]; then
  stxt="$(scope "$s")"
  if [ -n "$stxt" ]; then
    sec_ran=1
    counts="$(printf '%s\n' "$stxt" | grep -E '^RESUMEN:' | tail -n 1 \
      | sed -nE 's/^RESUMEN:[^(]*\(([^)]*)\).*/\1/p' \
      | awk -F/ 'NF >= 4 { a = $1; b = $2; gsub(/[^0-9]/, "", a); gsub(/[^0-9]/, "", b); if (a != "" && b != "") print a, b }')"
    if [ -z "$counts" ]; then why "07-security.md no declara el conteo (crítico/alto/medio/bajo)$of_pr"
    else
      set -- $counts
      [ "$1" = 0 ] && [ "$2" = 0 ] || why "07-security.md tiene hallazgos críticos o altos ($1/$2)$of_pr"
    fi
    printf '%s\n' "$stxt" | grep -Ei 'riesgo residual:' | tail -n 1 | grep -Eiq 'riesgo residual:[[:space:]]*\**aceptable' \
      || why "el riesgo residual de 07-security.md no es 'aceptable'$of_pr: lo acepta un humano"
  fi
fi

# 4) GATE 1 aprobado (nivel full).
if [ "$level" = full ]; then
  grep -Eq '^GATE 1 .*APROBADO' "$dir/gates.md" 2>/dev/null || why "no hay GATE 1 APROBADO en gates.md"
fi

# 5) El proposer o el designer marcaron que el GATE 2 es humano (disparador del proyecto).
#    Una línea condicional («humano si…») no lo marca; con varios PR, solo la del PR en curso.
for a in feature.md 01-proposal.md 03-design.md 00-explore.md; do
  m="$(gate2_human_marks "$dir/$a" "$pr" | head -n 1)"
  [ -n "$m" ] && why "$a marca el GATE 2 humano${pr:+ para el PR $pr} (disparador del proyecto): $(printf '%s' "$m" | cut -c1-120)"
done

# 6) El diff: ningún ADR PROPUESTO y ninguna ruta que el proyecto reserva al humano.
base="$BASE_BRANCH"
git -C "$wt" rev-parse -q --verify "origin/$BASE_BRANCH" >/dev/null && base="origin/$BASE_BRANCH"
if ! files="$(git -C "$wt" diff --name-only "$base"...HEAD 2>/dev/null)"; then
  why "no pude calcular el diff contra $base"
else
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if printf '%s' "$f" | grep -Eiq '(^|/)adrs?/' && [ -f "$wt/$f" ] && grep -Eq 'PROPUESTO' "$wt/$f"; then
      why "el diff trae un ADR en PROPUESTO: $f (lo firma un humano)"
    fi
    if [ -n "$HUMAN_PATHS" ] && printf '%s' "$f" | grep -Eq "$HUMAN_PATHS"; then
      why "el diff toca una ruta reservada al humano (SDD_HUMAN_PATHS): $f"
    fi
  done <<EOF
$files
EOF
fi

guard_config_changed && why "la rama cambia sdd-hooks.env, que define lo que el agente puede hacer solo: lo aprueba un humano"

# 7) Layout lite: cada S# en juego tiene veredicto PASS en 06-verify.md, y cada tarea quedó
#    cerrada con el commit que la contiene (sin prueba no hay checkoff). Con varios PR,
#    las tareas son las del PR en curso (o su archivo, si ya se archivó) y las S# las que
#    esas tareas citan.
if [ "$layout" = lite ] && [ -f "$dir/feature.md" ]; then
  if [ -n "$pr" ]; then
    tasks="$(pr_tasks "$dir/feature.md" "$pr")"
    [ -n "$(printf '%s' "$tasks" | tr -d '[:space:]')" ] || [ ! -f "$dir/feature-archive-PR$pr.md" ] \
      || tasks="$(pr_tasks "$dir/feature-archive-PR$pr.md" "$pr")"
    printf '%s\n' "$tasks" | grep -Eq '^[[:space:]]*- \[' || why "feature.md no tiene tareas para el PR $pr en '## Tasks'"
    specs="$(printf '%s\n' "$tasks" | cited_specs)"
    [ -n "$specs" ] || why "las tareas del PR $pr no citan ninguna S#"
  else
    tasks="$(section_body "$dir/feature.md" Tasks)"
    specs="$(section_body "$dir/feature.md" Specs | sed -nE 's/^[[:space:]]*[-*]?[[:space:]]*\**(S[0-9]+)[.):*].*/\1/p' | sort -u)"
    [ -n "$specs" ] || why "feature.md no numera specs (S1, S2…) en '## Specs'"
  fi
  for sid in $specs; do
    line="$(printf '%s\n' "$vtxt" | grep -E "(^|[^A-Za-z0-9])$sid([^0-9]|\$)" | grep -E 'PASS|FAIL' | tail -n 1)"
    case "$line" in
      *FAIL*) why "06-verify.md da FAIL en $sid$of_pr" ;;
      *PASS*) ;;
      *) why "06-verify.md no da veredicto para $sid$of_pr" ;;
    esac
  done
  open_t="$(printf '%s\n' "$tasks" | sed -nE 's/^[[:space:]]*- \[ \][[:space:]]*\**(T[0-9]+).*/\1/p' | tr '\n' ' ')"
  [ -z "$open_t" ] || why "tareas sin cerrar en feature.md${pr:+ (PR $pr)}: $open_t"
  nosha="$(printf '%s\n' "$tasks" | grep -E '^[[:space:]]*- \[[xX]\]' | grep -Ev '(^|[^0-9a-f])[0-9a-f]{7,40}([^0-9a-f]|$)' \
    | sed -nE 's/^[[:space:]]*- \[[xX]\][[:space:]]*\**(T[0-9]+).*/\1/p' | tr '\n' ' ')"
  [ -z "$nosha" ] || why "tareas cerradas sin el commit que las prueba: $nosha"
fi

# 8) Gasto proporcional al riesgo (review-plan.sh): en alto, review doble a ciegas y security.
tier="$(printf '%s\n' "${files:-}" | risk_tier)"
if [ "$tier" = alto ]; then
  r2="$dir/07-review-2.md"
  if [ ! -f "$r2" ]; then why "riesgo alto: falta la segunda review a ciegas (07-review-2.md)"
  else grep -Eiq 'veredicto:[[:space:]]*APROBADO' "$r2" || why "07-review-2.md no está APROBADO"
  fi
  [ -n "$sec_ran" ] || why "riesgo alto: falta 07-security.md${pr:+ (sección del PR $pr)} (el security-reviewer es obligatorio)"
fi

# 9) Un lockfile cambiado exige la madurez de las versiones nuevas (release-age.sh).
if printf '%s\n' "${files:-}" | grep -Eq '(^|/)(pnpm-lock\.yaml|package-lock\.json|go\.sum)$'; then
  printf '%s\n' "$vtxt" | grep -Eq '^release-age:[[:space:]]*OK' \
    || why "el diff cambia un lockfile y 06-verify.md no trae 'release-age: OK' (corre release-age.sh)"
fi

if [ -n "$reasons" ]; then
  printf 'GATE 2 HUMANO. Motivos:\n%s' "$reasons"; exit 1
fi

sec="no corrió"; [ -n "$sec_ran" ] && sec="sin críticos/altos, riesgo aceptable"
# Contrato: la primera línea es exactamente `GATE 2 · auto · sha: <sha de 40>`, que es lo
# que leen el hook y los scripts de merge de los proyectos; el detalle va en la siguiente.
printf 'GATE 2 · auto · sha: %s\n  %s · APROBADO%s · base: %s · riesgo %s · verify PASS · review APROBADO · security %s · sin ADR propuesto · sin rutas humanas\n' \
  "$head" "$(date +%Y-%m-%d)" "${pr:+ · PR $pr}" "$BASE_BRANCH" "$tier" "$sec" >> "$dir/gates.md"
echo "GATE 2 automático registrado para $head${pr:+ (PR $pr)} en $feature/gates.md."
exit 0
