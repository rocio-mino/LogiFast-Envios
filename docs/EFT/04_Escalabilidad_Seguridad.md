# IE8 — Parámetros de escalabilidad y seguridad en el pipeline

## Escalabilidad y disponibilidad

| Parámetro | Valor | Dónde |
|---|---|---|
| Réplicas mínimas / máximas | 2 / 4 | HPA `envios-svc` |
| Métricas del HPA | CPU 70 % y memoria 85 % **del contenedor `envios-svc`** (`ContainerResource`: el sidecar no distorsiona la medida) | HPA |
| Comportamiento del HPA | Subida inmediata (hasta +2 pods cada 30 s); bajada con ventana de 180 s (−1 pod por minuto) | HPA `behavior` |
| Requests / limits app | 250m–750m CPU, 384–512 Mi, almacenamiento efímero acotado | Deployment |
| Requests / limits sidecar | 50m–500m CPU, 64–256 Mi | Anotaciones `sidecar.istio.io/*` |
| Rolling update | `maxUnavailable: 0`, `maxSurge: 1` | Deployment |
| Reparto entre nodos | `topologySpreadConstraints` por hostname | Deployment |
| PodDisruptionBudget | `minAvailable: 1` | PDB |
| Balanceo | Externo: NLB → `istio-ingressgateway`. Interno: Envoy con `LEAST_REQUEST` | Istio |
| Resiliencia | Timeout 10 s, reintentos seguros, límite de conexiones, *outlier detection* | VirtualService / DestinationRule |
| Nodos | Node group 2–3 × t3.medium en 2 zonas | `deploy/eks/cluster.yaml.tpl` |

**Demostración:** `./scripts/load-test.sh` lanza Fortio contra el gateway y registra cada 15 s las réplicas actuales/deseadas y la CPU del HPA. Con 16 conexiones durante 3 minutos se ve subir el número de réplicas y, después, bajar gradualmente.

## Seguridad

| Medida | Herramienta | Bloquea |
|---|---|---|
| Vulnerabilidades en dependencias y código | Snyk Open Source + Snyk Code (≥ high) | Sí |
| Vulnerabilidades de la imagen | Snyk Container (critical); ECR con escaneo al subir y etiquetas inmutables | Sí |
| Calidad y hotspots | SonarCloud Quality Gate | Sí |
| Secretos | Gitleaks en todo el historial; secretos solo en GitHub Secrets y Kubernetes Secrets generados por el pipeline | Sí |
| Configuración segura | `audit-compliance.py` (CMP-01..10) | Sí |
| Pods | Pod Security `restricted`: no root, sin escalar privilegios, `drop ALL`, FS de solo lectura, seccomp | El clúster rechaza el pod |
| Red | Istio mTLS STRICT + AuthorizationPolicy por identidad + NetworkPolicy en PostgreSQL | El sidecar rechaza la conexión |
| Exposición | Solo `/api/envios` por el gateway; Actuator en el puerto interno 8081 | — |

## Cómo se controla desde el pipeline

- **Los parámetros viven en Git:** HPA, PDB, recursos, Istio. Cualquier cambio pasa por PR, revisión y los mismos controles.
- **Pre-producción primero:** la validación en kind aplica exactamente esos manifiestos y la auditoría verifica que sigan cumpliendo:
  - CMP-03: límites y seguridad de los contenedores;
  - CMP-09: mTLS y autorización;
  - CMP-10: aceptación y aprobación.
- **Producción después:** el despliegue usa siempre la imagen escaneada, por SHA y desde ECR inmutable. Antes de entregar tráfico verifica el HPA, el PDB, las réplicas y las políticas de Istio.
- **Variables protegidas:**
  - credenciales AWS, Docker Hub, Snyk y Sonar solo como secretos;
  - las de la base de datos y Grafana se generan aleatoriamente dentro del clúster;
  - en los PR no se publican imágenes ni se usan credenciales de despliegue.
