#!/usr/bin/env bash
# =============================================================================
# Pruebas de aceptación de LogiFast-Envios (EFT · IE13).
#
# Validan el servicio DESPLEGADO, a través del mismo punto de entrada que usa
# un cliente (istio-ingressgateway), con criterios de negocio, rendimiento y
# seguridad. Son bloqueantes: si un criterio falla el script termina con 1 y el
# pipeline no despliega en producción.
#
#   BASE_URL=http://127.0.0.1:18888 ./scripts/acceptance-tests.sh
#
# Variables:
#   BASE_URL       URL del punto de entrada (obligatoria)
#   ENVIRONMENT    nombre del entorno para el reporte (pre-produccion | produccion)
#   P95_MAX_MS     latencia máxima aceptada para el percentil 95 (por defecto 800)
#   PERF_REQUESTS  cantidad de consultas de la prueba de rendimiento (por defecto 40)
#   REPORT_DIR     carpeta de reportes (por defecto evidencias-aceptacion)
# Genera REPORT_DIR/acceptance-junit.xml y un resumen en $GITHUB_STEP_SUMMARY.
# Criterios documentados en docs/EFT/03_Aceptacion_y_Aprobaciones.md.
# =============================================================================
set -uo pipefail

BASE_URL="${BASE_URL:?Define BASE_URL (punto de entrada del servicio)}"
BASE_URL="${BASE_URL%/}"
ENVIRONMENT="${ENVIRONMENT:-pre-produccion}"
P95_MAX_MS="${P95_MAX_MS:-800}"
PERF_REQUESTS="${PERF_REQUESTS:-40}"
REPORT_DIR="${REPORT_DIR:-evidencias-aceptacion}"
API="${BASE_URL}/api/envios"
mkdir -p "${REPORT_DIR}"

results=()      # "ID|estado|segundos|detalle"
failed=0

CASE_OUT="$(mktemp)"
trap 'rm -f "${CASE_OUT}"' EXIT
run_case() {    # run_case ID "descripción" funcion  (sin subshell: los casos comparten ID)
  local id="$1" desc="$2" fn="$3" start end detail rc
  start="$(date +%s.%N)"
  "${fn}" > "${CASE_OUT}" 2>&1; rc=$?
  detail="$(tr '\n|' '  ' < "${CASE_OUT}" | sed 's/ *$//')"
  end="$(date +%s.%N)"
  local secs; secs="$(awk -v a="${start}" -v b="${end}" 'BEGIN{printf "%.3f", b-a}')"
  if [[ ${rc} -eq 0 ]]; then
    echo "  PASA  ${id} ${desc}${detail:+ — ${detail}}"
    results+=("${id}|ok|${secs}|${desc}|${detail}")
  else
    echo "  FALLA ${id} ${desc} — ${detail}"
    results+=("${id}|falla|${secs}|${desc}|${detail}")
    failed=$((failed + 1))
  fi
}

http() {        # http MÉTODO URL [JSON] -> imprime "código\ncuerpo"
  local method="$1" url="$2" body="${3:-}"
  if [[ -n "${body}" ]]; then
    curl -sS --max-time 10 -X "${method}" -H 'Content-Type: application/json' -d "${body}" -w '\n%{http_code}' "${url}"
  else
    curl -sS --max-time 10 -X "${method}" -w '\n%{http_code}' "${url}"
  fi
}
status_of() { tail -n 1 <<<"$1"; }
body_of()   { sed '$d' <<<"$1"; }

NOMBRE="Envio aceptacion ${ENVIRONMENT} $(date +%s)"
ID=""

ac01() {
  local r; r="$(http POST "${API}" "{\"nombre\":\"${NOMBRE}\",\"origen\":\"Santiago\",\"pesoKg\":2.5}")"
  [[ "$(status_of "${r}")" == "201" ]] || { echo "POST devolvió $(status_of "${r}")"; return 1; }
  ID="$(body_of "${r}" | jq -r '.id // empty')"
  [[ -n "${ID}" ]] || { echo "la respuesta no trae id"; return 1; }
  [[ "$(body_of "${r}" | jq -r '.nombre')" == "${NOMBRE}" ]] || { echo "el nombre no coincide"; return 1; }
  echo "id=${ID}"
}
ac02() {
  local r; r="$(http GET "${API}/${ID}")"
  [[ "$(status_of "${r}")" == "200" ]] || { echo "GET devolvió $(status_of "${r}")"; return 1; }
  # pesoKg se compara como número: PostgreSQL devuelve 2.50 (escala del NUMERIC) y H2 2.5
  body_of "${r}" | jq -e '.origen == "Santiago" and (.pesoKg | tonumber) == 2.5' >/dev/null \
    || { echo "datos distintos: $(body_of "${r}")"; return 1; }
}
ac03() {
  local r; r="$(http GET "${API}")"
  [[ "$(status_of "${r}")" == "200" ]] || { echo "GET lista devolvió $(status_of "${r}")"; return 1; }
  body_of "${r}" | jq -e --argjson id "${ID}" 'map(.id) | index($id) != null' >/dev/null \
    || { echo "el envío ${ID} no aparece en el listado"; return 1; }
}
ac04() {
  local r; r="$(http PUT "${API}/${ID}" "{\"nombre\":\"${NOMBRE} (editado)\",\"origen\":\"Valparaiso\",\"pesoKg\":3}")"
  [[ "$(status_of "${r}")" == "200" ]] || { echo "PUT devolvió $(status_of "${r}")"; return 1; }
  r="$(http GET "${API}/${ID}")"
  [[ "$(body_of "${r}" | jq -r '.origen')" == "Valparaiso" ]] || { echo "el cambio no quedó guardado"; return 1; }
}
ac05() {
  local before after r
  r="$(http GET "${API}")"; before="$(body_of "${r}" | jq 'length')"
  r="$(http POST "${API}" '{"origen":"Sin nombre"}')"
  [[ "$(status_of "${r}")" == "400" ]] || { echo "POST inválido devolvió $(status_of "${r}")"; return 1; }
  r="$(http GET "${API}")"; after="$(body_of "${r}" | jq 'length')"
  [[ "${before}" == "${after}" ]] || { echo "se creó un registro inválido (${before} -> ${after})"; return 1; }
}
ac06() {
  local code; code="$(status_of "$(http GET "${API}/999999999")")"
  [[ "${code}" == "404" ]] || { echo "inexistente devolvió ${code}"; return 1; }
}
ac07() {
  local code
  code="$(status_of "$(http DELETE "${API}/${ID}")")"
  [[ "${code}" == "204" ]] || { echo "DELETE devolvió ${code}"; return 1; }
  code="$(status_of "$(http GET "${API}/${ID}")")"
  [[ "${code}" == "404" ]] || { echo "tras eliminar, GET devolvió ${code}"; return 1; }
}
ac08() {
  local times errors=0 code t p95
  times="$(mktemp)"
  for _ in $(seq 1 "${PERF_REQUESTS}"); do
    read -r code t < <(curl -s -o /dev/null --max-time 10 -w '%{http_code} %{time_total}\n' "${API}")
    [[ "${code}" =~ ^5|^000 ]] && errors=$((errors + 1))
    echo "${t}" >> "${times}"
  done
  p95="$(sort -n "${times}" | awk '{a[NR]=$1} END{i=int(NR*0.95); if(i<1)i=1; printf "%d", a[i]*1000}')"
  rm -f "${times}"
  [[ ${errors} -eq 0 ]] || { echo "${errors} respuestas 5xx/sin respuesta de ${PERF_REQUESTS}"; return 1; }
  (( p95 <= P95_MAX_MS )) || { echo "p95=${p95} ms > ${P95_MAX_MS} ms"; return 1; }
  echo "${PERF_REQUESTS} consultas, 0 errores, p95=${p95} ms (máx ${P95_MAX_MS})"
}
ac09() {
  local path code
  for path in /actuator/prometheus /actuator/env /actuator/health /h2-console; do
    code="$(curl -s -o /dev/null --max-time 10 -w '%{http_code}' "${BASE_URL}${path}")"
    [[ "${code}" == "404" ]] || { echo "${path} accesible (${code})"; return 1; }
  done
}

echo "==> Pruebas de aceptación (${ENVIRONMENT}) contra ${BASE_URL}"
run_case AC-01 "Registrar un envío válido devuelve 201 con su id" ac01
if [[ -n "${ID}" ]]; then
  run_case AC-02 "El envío registrado se puede consultar con sus datos" ac02
  run_case AC-03 "El listado incluye el envío registrado" ac03
  run_case AC-04 "Actualizar un envío guarda los cambios" ac04
else
  for c in AC-02 AC-03 AC-04; do results+=("${c}|falla|0|depende de AC-01|sin envío creado"); failed=$((failed + 1)); done
fi
run_case AC-05 "Un envío sin nombre se rechaza (400) y no se guarda" ac05
run_case AC-06 "Consultar un envío inexistente devuelve 404" ac06
if [[ -n "${ID}" ]]; then
  run_case AC-07 "Eliminar un envío lo quita definitivamente" ac07
fi
run_case AC-08 "Rendimiento: sin errores 5xx y p95 bajo el umbral" ac08
run_case AC-09 "Seguridad: Actuator y H2 no se exponen por el punto de entrada" ac09

total=${#results[@]}
# --- Reporte JUnit (lo leen herramientas de CI y queda como evidencia) -------
xml_escape() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g'; }
{
  echo '<?xml version="1.0" encoding="UTF-8"?>'
  echo "<testsuite name=\"aceptacion-${ENVIRONMENT}\" tests=\"${total}\" failures=\"${failed}\" timestamp=\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\">"
  for r in "${results[@]}"; do
    IFS='|' read -r id st secs desc detail <<<"${r}"
    echo "  <testcase classname=\"aceptacion.${ENVIRONMENT}\" name=\"$(printf '%s %s' "${id}" "${desc}" | xml_escape)\" time=\"${secs}\">"
    [[ "${st}" == "falla" ]] && echo "    <failure message=\"$(printf '%s' "${detail}" | xml_escape)\"/>"
    echo "  </testcase>"
  done
  echo "</testsuite>"
} > "${REPORT_DIR}/acceptance-junit.xml"

# --- Resumen ------------------------------------------------------------------
summary="${REPORT_DIR}/acceptance-resumen.md"
{
  echo "## Pruebas de aceptación — ${ENVIRONMENT}"
  echo
  echo "**$((total - failed))/${total} criterios cumplidos** contra \`${BASE_URL}\`."
  echo
  echo "| Criterio | Descripción | Resultado | Detalle |"
  echo "|---|---|---|---|"
  for r in "${results[@]}"; do
    IFS='|' read -r id st secs desc detail <<<"${r}"
    echo "| ${id} | ${desc} | $([[ "${st}" == ok ]] && echo '✅' || echo '❌') | ${detail} |"
  done
} > "${summary}"
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then cat "${summary}" >> "${GITHUB_STEP_SUMMARY}"; fi

if (( failed > 0 )); then
  echo "PRUEBAS DE ACEPTACIÓN RECHAZADAS: ${failed}/${total} criterios fallaron"
  exit 1
fi
echo "PRUEBAS DE ACEPTACIÓN APROBADAS: ${total}/${total}"
