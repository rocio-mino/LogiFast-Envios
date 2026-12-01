# IE12 — Métricas con AWS CloudWatch

Requisito explícito de la EFT: usar AWS CloudWatch para analizar métricas. Se integra de dos formas, ambas automáticas.

## 1. Container Insights (infraestructura y logs)

`scripts/eks-cluster.sh create` instala el add-on **`amazon-cloudwatch-observability`** en el clúster. El add-on despliega en el namespace `amazon-cloudwatch`:
- **CloudWatch Agent** (DaemonSet): métricas de nodos, pods y contenedores en el namespace de métricas `ContainerInsights`. Por ejemplo `pod_cpu_utilization`, `pod_memory_utilization`, `pod_number_of_container_restarts`, `namespace_number_of_running_pods`, `node_cpu_utilization` y `node_memory_utilization`.
- **Fluent Bit** (DaemonSet): logs de todos los contenedores en `/aws/containerinsights/logifast-eks/application`. Incluye los access logs JSON del sidecar de Istio.

Los agentes publican con el rol de los nodos (`LabRole`).

**Hallazgo del despliegue del 01-12:** el add-on trae activado por defecto el auto-monitoreo de *Application Signals*. Este inyecta en todos los pods un init container de OpenTelemetry (`opentelemetry-auto-instrumentation-java`) sin `allowPrivilegeEscalation: false` ni `drop: [ALL]`. Pod Security `restricted` rechazó los pods de `envios-svc` y `postgres`, y el rollout no terminó: el control de seguridad funcionó, incluso frente a un componente de AWS.
- **Corrección en el clúster:** `aws eks update-addon ... --configuration-values '{"manager":{"applicationSignals":{"autoMonitor":{"monitorAllServices":false}}}}'`.
- **Corrección en el código:** la misma configuración en `scripts/eks-cluster.sh create`, más la anotación `instrumentation.opentelemetry.io/inject-java: "false"` en los pods.

Las métricas de Container Insights y los logs no dependen de esa función.

## 2. Métricas y registro del pipeline (CI/CD)

El job `Deploy cloud (AWS EKS)` ejecuta `scripts/cloudwatch.sh`:

| Paso | Qué hace |
|---|---|
| `setup` | Crea el grupo de logs `/logifast/cicd/despliegues` (14 días), 3 alarmas y el dashboard `LogiFast-Envios` desde `deploy/cloudwatch/dashboard.json` (idempotente) |
| `publish` | `put-metric-data` en el namespace `LogiFast/CICD`, dimensiones `Service=envios-svc` y `Environment=produccion`: `DeploymentSucceeded`, `DeployDurationSeconds`, `TestCoveragePercent` (JaCoCo), `AcceptanceTestsPassed` y `AcceptanceTestsFailed`. También guarda un registro JSON del despliegue (commit, imagen, digest, URL, ejecución, resultado de aceptación) |
| `verify` | **Bloqueante:** comprueba que `DeploymentSucceeded` y el registro del despliegue llegaron a CloudWatch. **Informativo:** cuenta las series de Container Insights del clúster (las primeras tardan unos 5 minutos) y muestra el estado de las alarmas |

## Dashboard y alarmas

Dashboard **`LogiFast-Envios`** (el enlace queda en el resumen del job):
- CPU y memoria por pod.
- Pods en ejecución y reinicios.
- CPU y memoria de los nodos.
- Duración del despliegue y cobertura.
- Despliegues y criterios de aceptación.
- Estado de las alarmas.
- Una consulta de Logs Insights sobre los logs de `logifast`.
- El registro de despliegues.

| Alarma | Condición | Decisión que apoya |
|---|---|---|
| `logifast-envios-reinicios-pods` | Algún contenedor de `envios-svc` se reinició | Revisar los logs del pod (caída, OOM) y, si coincide con un despliegue, hacer rollback |
| `logifast-envios-cpu-alta` | CPU de `envios-svc` > 80 % durante 5 min | Confirmar que el HPA escaló; si llegó al máximo, revisar los límites o el código |
| `logifast-envios-aceptacion-fallida` | Un despliegue registró criterios de aceptación fallidos | Bloquear nuevas promociones y revisar el reporte JUnit del run |

## Cómo complementa a Prometheus y Grafana

| | Prometheus + Grafana + Loki | CloudWatch |
|---|---|---|
| Dónde vive | Dentro del clúster (`observability`) | Servicio administrado de AWS, fuera del clúster |
| Métricas | De la aplicación (Micrometer: HTTP, JVM), de Istio (Envoy) y de cAdvisor; alta resolución (15 s) | De infraestructura EKS (nodos, pods, reinicios) y del pipeline CI/CD |
| Si el clúster falla | Se pierden los datos (`emptyDir`) y no hay alertas | Datos y alarmas siguen disponibles; queda el historial de despliegues |
| Uso principal | Diagnóstico fino del servicio y de la malla | Visión de plataforma, alarmas, auditoría de despliegues y retención |

Las 2 capas se cruzan por el commit (`/actuator/info`, anotación del Deployment, registro de CloudWatch Logs) y por el nombre del pod.

## Verificación manual

```bash
aws cloudwatch list-metrics --namespace LogiFast/CICD
aws cloudwatch list-metrics --namespace ContainerInsights --dimensions Name=ClusterName,Value=logifast-eks | head
aws logs tail /aws/containerinsights/logifast-eks/application --since 10m --filter-pattern '"logifast"'
aws cloudwatch describe-alarms --alarm-name-prefix logifast-envios --query 'MetricAlarms[].[AlarmName,StateValue]'
```

## Costos y limpieza

- Container Insights y los logs se cobran por volumen. La retención está acotada (7 y 14 días) y el clúster se usa solo durante la sesión de evidencias.
- `./scripts/eks-cluster.sh delete` ejecuta `scripts/cloudwatch.sh delete`: elimina el dashboard, las alarmas y los grupos de logs.
- Las métricas personalizadas no se pueden borrar; expiran solas y no generan costo si no se consultan.
