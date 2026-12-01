# EFT DOY0101 — Bloque de Martín (50 %)

Rama de trabajo: `feature/eft-martin-istio-cloudwatch`, creada desde `develop` (`20fcec5`, después del PR #40 de Rocío). Se integra por PR a `develop` y luego a `main`.

| Checklist | Qué se implementó | Dónde |
|---|---|---|
| IE8 Escalabilidad y seguridad | HPA por contenedor (CPU y memoria) con `behavior`, PDB, reparto entre nodos, balanceo `LEAST_REQUEST`, *outlier detection*; prueba de carga; seguridad por capas | [`04_Escalabilidad_Seguridad.md`](04_Escalabilidad_Seguridad.md), `scripts/load-test.sh` |
| IE9 Despliegue automático | Pipeline hasta EKS solo desde `main`, después de pre-producción y aceptación, con aprobación del environment `production`; trazabilidad por SHA | [`01_Kubernetes_Istio.md`](01_Kubernetes_Istio.md), job `Deploy cloud (AWS EKS)` |
| IE10 Orquestación + **Istio** | Istio 1.32 con CNI (compatible con Pod Security `restricted`), gateway como única entrada, mTLS STRICT, AuthorizationPolicy, reintentos y timeouts, métricas de Envoy en Prometheus/Grafana | [`01_Kubernetes_Istio.md`](01_Kubernetes_Istio.md), `deploy/istio/`, `deploy/k8s/base/istio.yaml` |
| **CloudWatch** | Container Insights (add-on), métricas y registro del pipeline, dashboard, 3 alarmas y verificación de llegada de datos | [`02_CloudWatch.md`](02_CloudWatch.md), `scripts/cloudwatch.sh`, `deploy/cloudwatch/dashboard.json` |
| IE13 Auditoría | Auditoría ampliada a 81 controles (nuevas CMP-09 malla y CMP-10 producción controlada); SonarCloud, Snyk, Gitleaks y Dependabot se mantienen bloqueantes | `scripts/audit-compliance.py`, `docs/EP3/07_Politicas_Cumplimiento.md` |
| Pruebas de aceptación | 9 criterios (negocio, rendimiento, seguridad) en pre-producción antes de EKS y como *smoke* en producción; reporte JUnit | [`03_Aceptacion_y_Aprobaciones.md`](03_Aceptacion_y_Aprobaciones.md), `scripts/acceptance-tests.sh` |
| Políticas de GitHub para despliegues | Protección de `develop`/`main` y environment `production` con revisores obligatorios y *prevent self-review* | [`03_Aceptacion_y_Aprobaciones.md`](03_Aceptacion_y_Aprobaciones.md) |

## Evidencias (`evidencias/EFT/Martin/`)

Capturas y salidas de ejecuciones reales (1 de diciembre de 2026, commit `78a8394`):

| Archivo | Contenido |
|---|---|
| `01-pr-checks.png` | PR de Martín con todos los checks en verde |
| `02-kind-istio-aceptacion.png` | Pre-producción en kind: verificación de Istio y aceptación 9/9 |
| `03-environment-production.png` | Environment `production`: revisores obligatorios, sin auto-aprobación, solo `main` |
| `03b-checks-requeridos-develop.png` | Checks requeridos en la protección de ramas |
| `04-aprobacion-despliegue.png` | API de GitHub: `rocio-mino` aprobó el despliegue a `production` (`can_admins_bypass: false`) |
| `04a-eks-creado-cloudwatch-addon.png` | Clúster EKS creado con el add-on de CloudWatch |
| `04b-production-deployments.png` | Historial de despliegues del environment `production` |
| `05-deploy-eks-resumen.png` | Aceptación 9/9 en producción (p95 172 ms) y resumen del despliegue (imagen ECR, digest, URL) |
| `05a-pipeline-main-deploy-eks.png` | Pipeline completo en `main` hasta *Deploy cloud (AWS EKS)* |
| `05b-summary-snyk-sonar.png` | Resúmenes de Snyk y del Quality Gate de SonarCloud en el mismo run |
| `06-pods-istio.txt` | Pods 2/2 (app + sidecar), Gateway, VirtualService, DestinationRule, PeerAuthentication STRICT, AuthorizationPolicy |
| `08-cloudwatch-dashboard.png` | Dashboard `LogiFast-Envios` durante la prueba de carga |
| `08b-cloudwatch-alarmas.png` | Las 3 alarmas en estado OK |
| `09-cloudwatch-container-insights.png` | Container Insights del clúster `logifast-eks` |
| `10-hpa-carga.txt` | Fortio: 75.074 peticiones, 100 % HTTP 200, ~417 qps; HPA escala de 2 a 4 réplicas |
| `11-aceptacion-bloqueada-real.png` | Fallo real de AC-02 que bloqueó el despliegue |
