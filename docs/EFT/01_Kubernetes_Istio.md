# IE9 · IE10 — Despliegue automático y orquestación con Kubernetes e Istio

Bloque de Martín para la EFT. Parte de lo construido en la EP3 (`docs/EP3/06_Despliegue_Kubernetes.md`) y agrega la malla de servicios **Istio**, el paso por **pre-producción con pruebas de aceptación** y la **aprobación** antes de producción.

## Arquitectura

```mermaid
flowchart LR
  cliente((Cliente)) --> nlb[NLB de AWS]
  subgraph eks[Amazon EKS · 2 nodos t3.medium · 2 zonas]
    subgraph istio[istio-system]
      gw[istio-ingressgateway]
      istiod[istiod · CA de la malla]
      cni[istio-cni-node]
    end
    subgraph app[logifast · Pod Security restricted · istio-injection]
      subgraph p1[pod envios-svc 1]
        a1[app :8080 / :8081] --- s1[sidecar Envoy]
      end
      subgraph p2[pod envios-svc 2]
        a2[app] --- s2[sidecar Envoy]
      end
      subgraph pg[pod postgres]
        db[(PostgreSQL)] --- s3[sidecar Envoy]
      end
    end
    subgraph obs[observability]
      prom[Prometheus] --> graf[Grafana]
      alloy[Alloy] --> loki[Loki] --> graf
    end
    cw[amazon-cloudwatch · agente + Fluent Bit]
  end
  nlb --> gw -- mTLS --> s1 & s2
  s1 & s2 -- mTLS --> s3
  prom -- :8081 métricas app / :15090 métricas Envoy --> p1 & p2
  cw --> cloudwatch[(AWS CloudWatch)]
```

## Recursos Kubernetes

| Recurso | Archivo | Para qué |
|---|---|---|
| Namespaces `logifast` y `observability` | `deploy/k8s/base/namespace.yaml`, `deploy/k8s/observability/namespace.yaml` | Pod Security `restricted`; `logifast` además con `istio-injection: enabled` |
| ServiceAccount `envios-svc` | `deploy/k8s/base/envios-svc.yaml` | Identidad SPIFFE del microservicio en la malla (`cluster.local/ns/logifast/sa/envios-svc`) |
| Deployment `envios-svc` (2 réplicas) | ídem | Rolling update sin caída (`maxUnavailable: 0`), réplicas repartidas entre nodos, probes startup/liveness/readiness en el puerto interno 8081 |
| Service `envios-svc` | ídem | ClusterIP con `appProtocol: http` (Istio aplica políticas y métricas L7) |
| HPA `envios-svc` | ídem | 2 a 4 réplicas por CPU (70 %) y memoria (85 %) **del contenedor de la app** (`ContainerResource`) |
| PDB `envios-svc` | ídem | Siempre al menos 1 réplica disponible durante mantenimientos |
| Deployment/Service `postgres` + NetworkPolicy | `deploy/k8s/base/postgres.yaml` | Base de datos; solo `envios-svc` llega al 5432 |
| Malla Istio | `deploy/k8s/base/istio.yaml` | Gateway, VirtualService, DestinationRule, PeerAuthentication y AuthorizationPolicy (abajo) |
| Observabilidad | `deploy/k8s/observability/` | Prometheus (incluye el job `istio-envoy`), Pushgateway, Loki, Alloy y Grafana con paneles de Istio |
| Overlays | `deploy/k8s/overlays/kind` y `eks` | Mismos manifiestos en pre-producción y producción; cambia solo cómo se publica el gateway |

## Istio

**Instalación** (`scripts/install-istio.sh` + `deploy/istio/istio-operator.yaml`): Istio 1.32.0 con `istioctl`, perfil `default`.
- **Istio CNI:** el sidecar no necesita un init container con privilegios (`NET_ADMIN`/`NET_RAW`), así que los pods siguen cumpliendo Pod Security `restricted`.
- **Access logs** en JSON por stdout: llegan a Loki (Alloy) y, en EKS, a CloudWatch Logs.
- **`holdApplicationUntilProxyStarts`:** la app no arranca antes que su proxy.
- **Recursos** acotados para los nodos del Learner Lab.

**Red (IE10/IE12)**

| Recurso | Configuración | Efecto |
|---|---|---|
| `Gateway logifast-gateway` | puerto 80 en `istio-ingressgateway` | Único punto de entrada externo (en EKS, un NLB) |
| `VirtualService envios-svc` | solo `prefix: /api/envios`; timeout 10 s; 2 reintentos en `connect-failure,refused-stream` | Actuator y H2 nunca se publican; los reintentos no duplican un POST |
| `DestinationRule envios-svc` | `ISTIO_MUTUAL`, `LEAST_REQUEST`, pool de conexiones, *outlier detection* (5 errores 5xx → réplica fuera 30 s) | Balanceo inteligente y aislamiento de réplicas defectuosas |

**Seguridad (zero trust)**

| Recurso | Regla |
|---|---|
| `PeerAuthentication default` | mTLS **STRICT** en todo `logifast` |
| `PeerAuthentication envios-svc-metricas` | Excepción solo en el puerto 8081 (`PERMISSIVE`), para que Prometheus, fuera de la malla, lea las métricas |
| `AuthorizationPolicy envios-svc` | `/api/envios` solo desde la identidad del gateway; el 8081 solo con `GET` |
| `AuthorizationPolicy postgres` | El 5432 solo desde la identidad `envios-svc` |

**Métricas de la malla:** cada sidecar expone en `:15090` las métricas `istio_requests_total`, `istio_request_duration_milliseconds` e `istio_tcp_*`. Prometheus las recolecta con el job `istio-envoy`, y Grafana suma 3 paneles: solicitudes por código, latencia p95 medida por el sidecar y tráfico por política de seguridad (`mutual_tls`).

## Flujo de despliegue automático (IE9)

| Etapa | Rama/evento | Qué ocurre |
|---|---|---|
| Controles | push a `develop`/`main` y PR a `develop`/`main` | Pruebas en contenedor, Snyk, SonarCloud, auditoría, imagen + Snyk Container (Rocío/EP3) |
| Entorno simulado | ídem | Docker Compose con observabilidad |
| **Pre-producción** (`Kubernetes (validación en kind)`) | ídem | Clúster kind efímero + **Istio** + manifiestos + verificación + **pruebas de aceptación** por el gateway |
| **Producción** (`Deploy cloud (AWS EKS)`) | solo `main`, con `CLOUD_DEPLOY_ENABLED=true` | Espera la **aprobación** del environment `production`; luego ECR → EKS → verificación → aceptación por el NLB → CloudWatch |

Trazabilidad: imagen etiquetada con el SHA (ECR inmutable y Docker Hub), `envios-build-info` con commit y ejecución en `/actuator/info`, anotación `kubernetes.io/change-cause` (`kubectl rollout history`), registro JSON en el artefacto `evidencia-eks-<sha7>` y en CloudWatch Logs (`/logifast/cicd/despliegues`).

## Verificaciones automáticas (`scripts/verify-k8s.sh`)

Health, liveness y readiness; commit en ejecución; imagen por SHA en cada réplica; réplicas, HPA y PDB; Pod Security; CRUD; Actuator no expuesto. Además, para Istio:
- todos los pods de `envios-svc` y `postgres` tienen sidecar `istio-proxy`;
- `PeerAuthentication` en STRICT;
- el gateway enruta `/api/envios` (200) y responde 404 a `/actuator/*` y `/h2-console`;
- **prueba negativa:** un pod fuera de la malla que llama a `envios-svc:8080` en texto plano es rechazado;
- Prometheus tiene `istio_requests_total` de `envios-svc`.

Por último revisa Loki, y en EKS el acceso por el NLB.

## Procedimiento en AWS Academy

1. **Clúster** (CloudShell): `./scripts/eks-cluster.sh create`. Crea el clúster y, al final, el add-on de CloudWatch Container Insights.
2. **GitHub:** secretos `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` y `AWS_SESSION_TOKEN` del lab, y variable `CLOUD_DEPLOY_ENABLED=true`. El environment `production` debe tener revisores (ver `03_Aceptacion_y_Aprobaciones.md`).
3. **Desplegar:** merge de `develop` a `main` (o *Run workflow* en `main`). Un revisor aprueba el despliegue en *Review deployments*.
4. **Revisar:**
   ```bash
   kubectl get pods -n logifast            # 2/2 contenedores por pod: app + istio-proxy
   kubectl get gateway,virtualservice,destinationrule,peerauthentication,authorizationpolicy -n logifast
   kubectl -n istio-system get svc istio-ingressgateway   # hostname del NLB
   ./scripts/load-test.sh                  # carga para ver el HPA escalar (IE8)
   ```
5. **Eliminar todo:** `./scripts/eks-cluster.sh delete` (namespaces y NLB de Istio, clúster, ECR, dashboard, alarmas y logs de CloudWatch) y luego `CLOUD_DEPLOY_ENABLED=false`.
