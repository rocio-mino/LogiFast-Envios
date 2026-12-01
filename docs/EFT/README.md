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

Se completan con ejecuciones reales:

| Archivo sugerido | Contenido |
|---|---|
| `01-pr-checks.png` | PR de Martín con todos los checks en verde |
| `02-kind-istio-aceptacion.png` | Job de pre-producción: verificación de Istio y tabla de aceptación 9/9 |
| `03-environment-production.png` | Configuración del environment `production` (revisores) |
| `04-aprobacion-despliegue.png` | Run en `main` esperando *Review deployments* y la aprobación |
| `05-deploy-eks-resumen.png` | Resumen del job de EKS (imagen, digest, URL del gateway, dashboard CloudWatch) |
| `06-pods-istio.png` | `kubectl get pods -n logifast` con 2/2 contenedores y recursos de Istio |
| `07-grafana-istio.png` | Paneles de Istio en Grafana |
| `08-cloudwatch-dashboard.png` | Dashboard `LogiFast-Envios` con datos |
| `09-cloudwatch-container-insights.png` | Container Insights del clúster (consola) |
| `10-hpa-carga.png` / `hpa-durante.txt` | Prueba de carga y HPA escalando |
| `11-aceptacion-bloqueada.png` | Demostración de bloqueo por aceptación |
| `12-recursos-eliminados.txt` | Salida de `./scripts/eks-cluster.sh delete` |
