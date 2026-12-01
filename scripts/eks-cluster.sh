#!/usr/bin/env bash
# =============================================================================
# Crear, consultar o eliminar el clúster EKS del proyecto (AWS Academy).
# Pensado para AWS CloudShell o una terminal con AWS CLI + eksctl + kubectl
# y las credenciales del Learner Lab cargadas.
#
#   ./scripts/eks-cluster.sh create   # ~20-25 min (clúster + Container Insights)
#   ./scripts/eks-cluster.sh status
#   ./scripts/eks-cluster.sh delete   # borra balanceador, clúster y repositorio ECR
#
# Variables: AWS_REGION (us-east-1), EKS_CLUSTER_NAME (logifast-eks),
#            ECR_REPOSITORY (logifast-envios), KEEP_ECR=1 para conservar las imágenes.
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")/.."

ACTION="${1:-status}"
export AWS_REGION="${AWS_REGION:-us-east-1}"
export EKS_CLUSTER_NAME="${EKS_CLUSTER_NAME:-logifast-eks}"
ECR_REPOSITORY="${ECR_REPOSITORY:-logifast-envios}"

for tool in aws eksctl kubectl; do
  command -v "${tool}" >/dev/null || { echo "ERROR: falta '${tool}' (ver docs/EP3/06_Despliegue_Kubernetes.md)" >&2; exit 1; }
done

AWS_ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)" \
  || { echo "ERROR: credenciales AWS inválidas o expiradas (inicia el Learner Lab)" >&2; exit 1; }
export AWS_ACCOUNT_ID
echo "Cuenta ${AWS_ACCOUNT_ID} · región ${AWS_REGION} · clúster ${EKS_CLUSTER_NAME}"

render_config() {
  local out
  out="$(mktemp --suffix=.yaml)"
  sed -e "s/\${AWS_ACCOUNT_ID}/${AWS_ACCOUNT_ID}/g" \
      -e "s/\${AWS_REGION}/${AWS_REGION}/g" \
      -e "s/\${EKS_CLUSTER_NAME}/${EKS_CLUSTER_NAME}/g" \
      deploy/eks/cluster.yaml.tpl > "${out}"
  echo "${out}"
}

case "${ACTION}" in
  create)
    cfg="$(render_config)"
    echo "==> Configuración generada (${cfg}):"
    cat "${cfg}"
    eksctl create cluster -f "${cfg}"
    aws eks update-kubeconfig --name "${EKS_CLUSTER_NAME}" --region "${AWS_REGION}"
    kubectl get nodes -o wide

    echo "==> CloudWatch Container Insights (add-on amazon-cloudwatch-observability)"
    # Usa el rol de los nodos (LabRole) para publicar métricas y logs en CloudWatch.
    # Application Signals queda sin auto-monitoreo: inyecta un init container de
    # OpenTelemetry sin securityContext endurecido y Pod Security "restricted" rechaza
    # los pods (visto en el despliegue del 01-12). Las métricas y logs no se ven afectados.
    cw_config='{"manager":{"applicationSignals":{"autoMonitor":{"monitorAllServices":false}}}}'
    if aws eks create-addon --cluster-name "${EKS_CLUSTER_NAME}" --addon-name amazon-cloudwatch-observability \
         --resolve-conflicts OVERWRITE --configuration-values "${cw_config}" >/dev/null 2>&1 \
       || aws eks describe-addon --cluster-name "${EKS_CLUSTER_NAME}" --addon-name amazon-cloudwatch-observability >/dev/null 2>&1; then
      aws eks wait addon-active --cluster-name "${EKS_CLUSTER_NAME}" --addon-name amazon-cloudwatch-observability \
        && echo "    add-on activo" || echo "    AVISO: el add-on no quedó activo; revisar en la consola de EKS"
      kubectl -n amazon-cloudwatch get pods -o wide || true
    else
      echo "    AVISO: no se pudo instalar el add-on (permisos del Learner Lab). El pipeline igual publica sus métricas."
    fi
    echo
    echo "Clúster listo. Siguiente paso: configurar secretos/variables en GitHub"
    echo "y ejecutar el workflow (docs/EP3/06_Despliegue_Kubernetes.md)."
    ;;
  status)
    eksctl get cluster --region "${AWS_REGION}" || true
    if aws eks describe-cluster --name "${EKS_CLUSTER_NAME}" >/dev/null 2>&1; then
      aws eks update-kubeconfig --name "${EKS_CLUSTER_NAME}" --region "${AWS_REGION}" >/dev/null
      kubectl get nodes -o wide
      kubectl get pods,svc,hpa -n logifast -o wide || true
      kubectl get pods -n observability || true
    fi
    ;;
  delete)
    if aws eks describe-cluster --name "${EKS_CLUSTER_NAME}" >/dev/null 2>&1; then
      aws eks update-kubeconfig --name "${EKS_CLUSTER_NAME}" --region "${AWS_REGION}" >/dev/null
      echo "==> 1. Eliminando namespaces (libera el Network Load Balancer del gateway de Istio)"
      kubectl delete namespace logifast observability istio-system --ignore-not-found --wait=true --timeout=10m || true
      aws eks delete-addon --cluster-name "${EKS_CLUSTER_NAME}" --addon-name amazon-cloudwatch-observability >/dev/null 2>&1 || true
      echo "==> 2. Eliminando el clúster y su VPC (CloudFormation)"
      cfg="$(render_config)"
      if ! eksctl delete cluster -f "${cfg}" --wait --disable-nodegroup-eviction; then
        # Visto el 24-11: EKS puede quedar "UPDATING" tras borrar los nodos (error 409).
        echo "    Reintento: esperando que el clúster vuelva a ACTIVE..."
        aws eks wait cluster-active --name "${EKS_CLUSTER_NAME}" 2>/dev/null || sleep 120
        eksctl delete cluster -f "${cfg}" --wait --disable-nodegroup-eviction
      fi
    else
      echo "El clúster ${EKS_CLUSTER_NAME} no existe."
    fi
    if [[ "${KEEP_ECR:-0}" != "1" ]]; then
      echo "==> 3. Eliminando el repositorio ECR ${ECR_REPOSITORY}"
      aws ecr delete-repository --repository-name "${ECR_REPOSITORY}" --force >/dev/null 2>&1 || true
    fi
    echo "==> 4. Eliminando dashboard, alarmas y grupos de logs de CloudWatch"
    bash scripts/cloudwatch.sh delete || true
    echo "==> Verificación de recursos remanentes"
    aws eks list-clusters --output table
    aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerName' --output table || true
    echo "Recuerda poner CLOUD_DEPLOY_ENABLED=false en las variables del repositorio."
    ;;
  *)
    echo "Uso: $0 create|status|delete" >&2
    exit 2
    ;;
esac
