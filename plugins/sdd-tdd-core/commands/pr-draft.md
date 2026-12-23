---
description: Redacta el PR con la única plantilla permitida (Qué cambia · Por qué · Verificación) a partir de la spec y del reporte del verifier, y lo abre con gh solo si el humano lo confirma.
argument-hint: "[ruta a docs/sdd/<feature>/ | vacío = la feature activa del worktree]"
---

Redacta la descripción del PR para la feature en:
$ARGUMENTS
(si está vacío, usa la feature activa del worktree: `$(git rev-parse --absolute-git-dir)/sdd-current`, o `docs/sdd/.current` si ese archivo no existe y estás en el checkout principal).

Insumos: el encabezado y `## Specs` de `feature.md` (lite) o `02-spec.md` (RESUMEN y OBJETIVO, classic), `06-verify.md` (tabla de checks y sha), `05-apply-progress.md` (solo para confirmar el alcance). Carga la skill `delivery-workflow`.

Plantilla EXACTA (no agregues secciones, no quites ninguna). Título en inglés; cuerpo en español neutro y breve: ≤ 8 líneas en total.

```
<type>(<scope>): <imperative summary in English, ≤ 72 characters>

## Qué cambia
<1–3 líneas, en presente, qué hace el cambio>

## Por qué
<una línea; omite la sección solo si es evidente por el título>

## Verificación
<comando → resultado literal, uno por línea, tomados de 06-verify.md; incluye el sha verificado>
```

Prohibido en el PR: referencias a otros PR, nombres de personas, ADRs, análisis de riesgo, orden de merge, recomendaciones, alternativas descartadas, avisos sobre lo que pasa al mergear, menciones a IA o al proceso. Todo eso vive en `docs/sdd/<feature>/` y en la conversación.

Pasos:
1. Muestra el título y el cuerpo completos.
2. Pregunta: "¿Abro el PR contra `<rama base>`?" y **espera la respuesta**. Con `SDD_AUTONOMY=auto` y un `GATE 2 · auto · sha:` que cubre el HEAD actual en `gates.md`, no preguntas: lo abres.
3. Solo con confirmación: `gh pr create --base <rama base> --title "<título>" --body "$(cat <<'EOF' … EOF)"`. Nunca `--web` sin pedirlo, nunca merge. Si `gh pr` responde 403 (sesión en la nube), escribe el cuerpo en un archivo temporal y usa `bash ${CLAUDE_PLUGIN_ROOT}/hooks/pr-api.sh open --title "<título>" --body-file <archivo>`.
