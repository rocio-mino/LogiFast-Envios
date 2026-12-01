#!/usr/bin/env bash
# =============================================================================
# AWS CloudWatch para LogiFast-Envios (EFT · IE12).
#
#   ./scripts/cloudwatch.sh setup     # grupo de logs, alarmas y dashboard (idempotente)
#   ./scripts/cloudwatch.sh publish   # métricas y registro del despliegue actual
#   ./scripts/cloudwatch.sh verify    # comprueba que los datos llegaron (falla si no)
#   ./scripts/cloudwatch.sh delete    # elimina dashboard, alarmas y grupos de logs
#
# Fuentes de datos:
#  - Container Insights (add-on amazon-cloudwatch-observability, instalado por
#    scripts/eks-cluster.sh create): CPU/memoria de nodos y pods, reinicios y
#    logs de los contenedores en /aws/containerinsights/<clúster>/application.
#  - Pipeline CI/CD (este script, paso publish): métricas personalizadas en el
#    namespace LogiFast/CICD y un registro JSON por despliegue en
#    /logifast/cicd/despliegues (commit, imagen, digest, resultado, ejecución).
#
# Variables: AWS_REGION, EKS_CLUSTER_NAME; para publish además GIT_COMMIT,
# IMAGE_REF, IMAGE_DIGEST, PIPELINE_RUN, DEPLOY_DURATION_SECONDS, JACOCO_CSV,
# ACCEPTANCE_JUNIT, PUBLIC_URL.
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")/.."

ACTION="${1:?Uso: $0 setup|publish|verify|delete}"
AWS_REGION="${AWS_REGION:-us-east-1}"
CLUSTER="${EKS_CLUSTER_NAME:-logifast-eks}"
NAMESPACE_METRICS="LogiFast/CICD"
DIMS="Name=Service,Value=envios-svc Name=Environment,Value=produccion"
DEPLOY_LOG_GROUP="/logifast/cicd/despliegues"
DASHBOARD="LogiFast-Envios"
export AWS_DEFAULT_REGION="${AWS_REGION}"

account() { aws sts get-caller-identity --query Account --output text; }

case "${ACTION}" in
  setup)
    acct="$(account)"
    echo "==> Grupo de logs ${DEPLOY_LOG_GROUP} (retención 14 días)"
    aws logs create-log-group --log-group-name "${DEPLOY_LOG_GROUP}" 2>/dev/null || true
    aws logs put-retention-policy --log-group-name "${DEPLOY_LOG_GROUP}" --retention-in-days 14
    aws logs put-retention-policy --log-group-name "/aws/containerinsights/${CLUSTER}/application" \
      --retention-in-days 7 2>/dev/null || echo "    (el grupo de Container Insights se crea cuando llegan los primeros logs)"

    echo "==> Alarmas"
    aws cloudwatch put-metric-alarm --alarm-name logifast-envios-reinicios-pods \
      --alarm-description "Algún contenedor de envios-svc se reinició (posible caída o OOM)" \
      --namespace ContainerInsights --metric-name pod_number_of_container_restarts \
      --dimensions "Name=ClusterName,Value=${CLUSTER}" Name=Namespace,Value=logifast Name=PodName,Value=envios-svc \
      --statistic Maximum --period 60 --evaluation-periods 1 --threshold 0 \
      --comparison-operator GreaterThanThreshold --treat-missing-data notBreaching
    aws cloudwatch put-metric-alarm --alarm-name logifast-envios-cpu-alta \
      --alarm-description "CPU promedio de envios-svc sobre 80% por 5 minutos" \
      --namespace ContainerInsights --metric-name pod_cpu_utilization \
      --dimensions "Name=ClusterName,Value=${CLUSTER}" Name=Namespace,Value=logifast Name=PodName,Value=envios-svc \
      --statistic Average --period 60 --evaluation-periods 5 --threshold 80 \
      --comparison-operator GreaterThanThreshold --treat-missing-data notBreaching
    # shellcheck disable=SC2086
    aws cloudwatch put-metric-alarm --alarm-name logifast-envios-aceptacion-fallida \
      --alarm-description "Un despliegue registró criterios de aceptación fallidos" \
      --namespace "${NAMESPACE_METRICS}" --metric-name AcceptanceTestsFailed --dimensions ${DIMS} \
      --statistic Sum --period 300 --evaluation-periods 1 --threshold 0 \
      --comparison-operator GreaterThanThreshold --treat-missing-data notBreaching

    echo "==> Dashboard ${DASHBOARD}"
    body="$(sed -e "s/\${CLUSTER}/${CLUSTER}/g" -e "s/\${REGION}/${AWS_REGION}/g" -e "s/\${ACCOUNT}/${acct}/g" \
      deploy/cloudwatch/dashboard.json | jq -c .)"
    aws cloudwatch put-dashboard --dashboard-name "${DASHBOARD}" --dashboard-body "${body}" \
      --query 'DashboardValidationMessages' --output text
    echo "https://${AWS_REGION}.console.aws.amazon.com/cloudwatch/home?region=${AWS_REGION}#dashboards/dashboard/${DASHBOARD}"
    ;;

  publish)
    : "${GIT_COMMIT:?Define GIT_COMMIT}"
    ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    metrics=()
    add() { metrics+=("MetricName=$1,Value=$2,Unit=$3,Timestamp=${ts},Dimensions=[{Name=Service,Value=envios-svc},{Name=Environment,Value=produccion}]"); }
    add DeploymentSucceeded 1 Count
    [[ -n "${DEPLOY_DURATION_SECONDS:-}" ]] && add DeployDurationSeconds "${DEPLOY_DURATION_SECONDS}" Seconds
    if [[ -f "${JACOCO_CSV:-target/site/jacoco/jacoco.csv}" ]]; then
      cov="$(awk -F, 'NR>1{m+=$8;c+=$9} END{if(m+c>0) printf "%.2f", c/(m+c)*100}' "${JACOCO_CSV:-target/site/jacoco/jacoco.csv}")"
      [[ -n "${cov}" ]] && add TestCoveragePercent "${cov}" Percent
    fi
    passed=0; failed=0
    if [[ -f "${ACCEPTANCE_JUNIT:-}" ]]; then
      total="$(grep -o 'tests="[0-9]*"' "${ACCEPTANCE_JUNIT}" | head -1 | tr -dc '0-9')"
      failed="$(grep -o 'failures="[0-9]*"' "${ACCEPTANCE_JUNIT}" | head -1 | tr -dc '0-9')"
      passed=$(( ${total:-0} - ${failed:-0} ))
      add AcceptanceTestsPassed "${passed}" Count
      add AcceptanceTestsFailed "${failed:-0}" Count
    fi
    echo "==> put-metric-data ${NAMESPACE_METRICS} (${#metrics[@]} métricas)"
    aws cloudwatch put-metric-data --namespace "${NAMESPACE_METRICS}" --metric-data "${metrics[@]}"

    echo "==> Registro del despliegue en ${DEPLOY_LOG_GROUP}"
    stream="despliegue-$(date -u +%Y%m%d-%H%M%S)-${GIT_COMMIT:0:7}"
    aws logs create-log-stream --log-group-name "${DEPLOY_LOG_GROUP}" --log-stream-name "${stream}"
    record="$(jq -cn --arg fecha "${ts}" --arg commit "${GIT_COMMIT}" --arg imagen "${IMAGE_REF:-}" \
      --arg digest "${IMAGE_DIGEST:-}" --arg ejecucion "${PIPELINE_RUN:-}" --arg url "${PUBLIC_URL:-}" \
      --arg duracion "${DEPLOY_DURATION_SECONDS:-}" --argjson aprobados "${passed}" --argjson fallidos "${failed:-0}" \
      '{fecha:$fecha, resultado:"exitoso", commit:$commit, imagen:$imagen, digest:$digest, ejecucion:$ejecucion,
        url_publica:$url, duracion_s:$duracion, aceptacion:{aprobados:$aprobados, fallidos:$fallidos}}')"
    events="$(jq -cn --argjson t "$(( $(date +%s) * 1000 ))" --arg m "${record}" '[{timestamp:$t, message:$m}]')"
    aws logs put-log-events --log-group-name "${DEPLOY_LOG_GROUP}" --log-stream-name "${stream}" \
      --log-events "${events}" >/dev/null
    echo "${record}" | jq .
    ;;

  verify)
    echo "==> Métricas del pipeline en ${NAMESPACE_METRICS} (bloqueante)"
    found=""
    for _ in $(seq 1 24); do   # CloudWatch tarda hasta ~2 minutos en exponer un dato nuevo
      # shellcheck disable=SC2086
      found="$(aws cloudwatch get-metric-statistics --namespace "${NAMESPACE_METRICS}" \
        --metric-name DeploymentSucceeded --dimensions ${DIMS} \
        --start-time "$(date -u -d '-30 min' +%Y-%m-%dT%H:%M:%SZ)" --end-time "$(date -u -d '+5 min' +%Y-%m-%dT%H:%M:%SZ)" \
        --period 60 --statistics Sum --query 'length(Datapoints)' --output text)"
      [[ "${found}" =~ ^[1-9] ]] && break
      sleep 10
    done
    [[ "${found}" =~ ^[1-9] ]] || { echo "FALLO: CloudWatch no recibió DeploymentSucceeded"; exit 1; }
    echo "  OK  ${NAMESPACE_METRICS}/DeploymentSucceeded con ${found} dato(s) en los últimos 30 minutos"
    aws cloudwatch list-metrics --namespace "${NAMESPACE_METRICS}" --query 'Metrics[].MetricName' --output text \
      | tr '\t' '\n' | sort -u | sed 's/^/      /'

    echo "==> Registro del despliegue en CloudWatch Logs (bloqueante)"
    n="$(aws logs filter-log-events --log-group-name "${DEPLOY_LOG_GROUP}" --start-time "$(( ($(date +%s) - 1800) * 1000 ))" \
      --query 'length(events)' --output text)"
    [[ "${n}" =~ ^[1-9] ]] || { echo "FALLO: no hay registros recientes en ${DEPLOY_LOG_GROUP}"; exit 1; }
    echo "  OK  ${n} registro(s) de despliegue en ${DEPLOY_LOG_GROUP}"

    echo "==> Container Insights (informativo: las primeras métricas tardan ~5 minutos)"
    ci="$(aws cloudwatch list-metrics --namespace ContainerInsights \
      --dimensions "Name=ClusterName,Value=${CLUSTER}" --query 'length(Metrics)' --output text 2>/dev/null || echo 0)"
    logs="$(aws logs describe-log-groups --log-group-name-prefix "/aws/containerinsights/${CLUSTER}/" \
      --query 'length(logGroups)' --output text 2>/dev/null || echo 0)"
    if [[ "${ci}" =~ ^[1-9] ]]; then
      echo "  OK  ${ci} series de ContainerInsights para ${CLUSTER}; ${logs} grupo(s) de logs"
    else
      msg="Container Insights todavía sin métricas para ${CLUSTER} (revisar el add-on amazon-cloudwatch-observability)"
      echo "  AVISO ${msg}"
      if [[ -n "${GITHUB_ACTIONS:-}" ]]; then echo "::warning title=CloudWatch::${msg}"; fi
    fi
    aws cloudwatch describe-alarms --alarm-name-prefix logifast-envios \
      --query 'MetricAlarms[].[AlarmName,StateValue]' --output table
    ;;

  delete)
    aws cloudwatch delete-dashboards --dashboard-names "${DASHBOARD}" 2>/dev/null || true
    aws cloudwatch delete-alarms --alarm-names logifast-envios-reinicios-pods logifast-envios-cpu-alta \
      logifast-envios-aceptacion-fallida 2>/dev/null || true
    for g in "${DEPLOY_LOG_GROUP}" $(aws logs describe-log-groups --log-group-name-prefix "/aws/containerinsights/${CLUSTER}/" \
               --query 'logGroups[].logGroupName' --output text 2>/dev/null); do
      aws logs delete-log-group --log-group-name "${g}" 2>/dev/null && echo "    grupo de logs ${g} eliminado" || true
    done
    echo "Dashboard, alarmas y grupos de logs eliminados (las métricas personalizadas expiran solas)."
    ;;

  *) echo "Uso: $0 setup|publish|verify|delete" >&2; exit 2 ;;
esac
