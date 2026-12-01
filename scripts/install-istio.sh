#!/usr/bin/env bash
# =============================================================================
# Instala (o actualiza en el mismo lugar) Istio en el clúster actual.
#
#   ./scripts/install-istio.sh kind   # pre-producción en GitHub Actions
#   ./scripts/install-istio.sh eks    # AWS EKS
#
# Descarga istioctl desde el release oficial de GitHub, verificando su SHA-256,
# si no está instalado en la versión esperada.
# Variables: ISTIO_VERSION (por defecto 1.32.0), ISTIO_BIN_DIR (~/.local/bin).
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")/.."

TARGET="${1:?Uso: $0 kind|eks}"
ISTIO_VERSION="${ISTIO_VERSION:-1.32.0}"
ISTIO_BIN_DIR="${ISTIO_BIN_DIR:-${HOME}/.local/bin}"
ISTIOCTL="${ISTIO_BIN_DIR}/istioctl"

if [[ ! -x "${ISTIOCTL}" ]] || ! "${ISTIOCTL}" version --remote=false 2>/dev/null | grep -q "${ISTIO_VERSION}"; then
  echo "==> Descargando istioctl ${ISTIO_VERSION}"
  tmp="$(mktemp -d)"
  file="istioctl-${ISTIO_VERSION}-linux-amd64.tar.gz"
  base="https://github.com/istio/istio/releases/download/${ISTIO_VERSION}"
  curl -fsSL -o "${tmp}/${file}" "${base}/${file}"
  curl -fsSL -o "${tmp}/${file}.sha256" "${base}/${file}.sha256"
  (cd "${tmp}" && sha256sum --check "${file}.sha256")
  tar -xzf "${tmp}/${file}" -C "${tmp}"
  mkdir -p "${ISTIO_BIN_DIR}"
  install -m 0755 "${tmp}/istioctl" "${ISTIOCTL}"
  rm -rf "${tmp}"
fi
"${ISTIOCTL}" version --remote=false

extra=()
if [[ "${TARGET}" == "kind" ]]; then
  # kind no tiene balanceador de carga: el gateway se publica como NodePort y
  # las pruebas llegan a él con kubectl port-forward.
  extra+=(--set values.gateways.istio-ingressgateway.type=NodePort)
fi

echo "==> Instalando Istio ${ISTIO_VERSION} (${TARGET})"
"${ISTIOCTL}" install -y -f deploy/istio/istio-operator.yaml "${extra[@]}"

kubectl -n istio-system rollout status deployment/istiod --timeout=300s
kubectl -n istio-system rollout status deployment/istio-ingressgateway --timeout=300s
kubectl -n istio-system rollout status daemonset/istio-cni-node --timeout=300s
kubectl -n istio-system get pods -o wide
echo "ISTIO ${ISTIO_VERSION} LISTO"
