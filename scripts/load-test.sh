#!/usr/bin/env bash
# =============================================================================
# Prueba de carga para demostrar el autoescalado (EFT · IE8).
#
# Lanza un pod de Fortio (generador de carga del proyecto Istio) que consulta el
# API a través del istio-ingressgateway, y registra cómo el HPA sube réplicas
# de envios-svc y cómo Istio reparte las solicitudes entre ellas.
#
#   DURATION=180s CONCURRENCY=16 ./scripts/load-test.sh
#
# Requiere metrics-server (EKS lo instala como add-on). Evidencia en
# evidencias-carga/: estado del HPA cada 15 s y el resumen de Fortio.
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")/.."

DURATION="${DURATION:-180s}"
CONCURRENCY="${CONCURRENCY:-16}"
QPS="${QPS:-0}"                      # 0 = tan rápido como responda el servicio
TARGET="${TARGET:-http://istio-ingressgateway.istio-system/api/envios}"
OUT="${EVIDENCE_DIR:-evidencias-carga}"
NS=observability
POD="fortio-carga-$(date +%s)"
mkdir -p "${OUT}"

echo "==> Estado inicial"
kubectl -n logifast get hpa envios-svc | tee "${OUT}/hpa-antes.txt"
kubectl -n logifast top pods 2>/dev/null | tee "${OUT}/top-antes.txt" || true

overrides="$(jq -cn --arg n "${POD}" --arg d "${DURATION}" --arg c "${CONCURRENCY}" --arg q "${QPS}" --arg t "${TARGET}" '{
  apiVersion:"v1", spec:{
    securityContext:{runAsNonRoot:true, runAsUser:1000, seccompProfile:{type:"RuntimeDefault"}},
    containers:[{name:$n, image:"fortio/fortio:1.76.1",
      args:["load","-t",$d,"-c",$c,"-qps",$q,"-allow-initial-errors",$t],
      resources:{requests:{cpu:"200m",memory:"64Mi"},limits:{cpu:"1",memory:"256Mi"}},
      securityContext:{allowPrivilegeEscalation:false, readOnlyRootFilesystem:true, capabilities:{drop:["ALL"]}}}]}}')"

echo "==> Carga: ${CONCURRENCY} conexiones durante ${DURATION} contra ${TARGET}"
kubectl -n "${NS}" run "${POD}" --image=fortio/fortio:1.76.1 --restart=Never --overrides="${overrides}" >/dev/null

{
  echo "hora      réplicas_actuales/deseadas  objetivo_cpu"
  while [[ "$(kubectl -n "${NS}" get pod "${POD}" -o jsonpath='{.status.phase}' 2>/dev/null)" =~ ^(Pending|Running)$ ]]; do
    kubectl -n logifast get hpa envios-svc \
      -o jsonpath='{.status.currentReplicas}/{.status.desiredReplicas}  {.status.currentMetrics[0].containerResource.current.averageUtilization}%{"\n"}' \
      | sed "s/^/$(date +%H:%M:%S)  /"
    sleep 15
  done
} | tee "${OUT}/hpa-durante.txt"

kubectl -n "${NS}" logs "${POD}" | tail -25 | tee "${OUT}/fortio-resumen.txt"
kubectl -n "${NS}" delete pod "${POD}" --wait=false >/dev/null

echo "==> Estado final (el HPA baja réplicas gradualmente: ventana de 180 s)"
kubectl -n logifast get hpa envios-svc | tee "${OUT}/hpa-despues.txt"
kubectl -n logifast get pods -l app.kubernetes.io/name=envios-svc -o wide | tee "${OUT}/pods-despues.txt"
kubectl -n logifast describe hpa envios-svc | sed -n '/Events:/,$p' | tee "${OUT}/hpa-eventos.txt"
