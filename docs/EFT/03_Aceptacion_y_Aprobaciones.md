# IE13 — Pruebas de aceptación y políticas de GitHub para despliegues

## Pruebas de aceptación (`scripts/acceptance-tests.sh`)

Validan el servicio **desplegado** entrando por el mismo punto que un cliente, el `istio-ingressgateway`. Son distintas de las pruebas unitarias y Cucumber de `build-and-test`, que corren sobre el código antes de construir la imagen.

| Criterio | Qué se exige |
|---|---|
| AC-01 | Registrar un envío válido devuelve 201 con su `id` y los datos enviados |
| AC-02 | El envío registrado se puede consultar con los mismos datos |
| AC-03 | El listado incluye el envío registrado |
| AC-04 | Actualizar un envío guarda los cambios |
| AC-05 | Un envío sin nombre se rechaza (400) y no se guarda |
| AC-06 | Consultar un envío inexistente devuelve 404 |
| AC-07 | Eliminar un envío lo quita definitivamente (204 y luego 404) |
| AC-08 | Rendimiento: N consultas seguidas sin errores 5xx y p95 bajo el umbral (800 ms en pre-producción, 1500 ms en producción por la latencia de Internet) |
| AC-09 | Seguridad: `/actuator/*` y `/h2-console` no se exponen por el punto de entrada |

El script genera `acceptance-junit.xml` y una tabla en el resumen del job, y termina con código 1 si falla cualquier criterio.

**Dónde corren**

| Momento | Job | Si fallan |
|---|---|---|
| **Antes de producción** | `Kubernetes (validación en kind)`: pre-producción con Istio, después de desplegar y verificar | El job falla y `Deploy cloud (AWS EKS)` no se ejecuta (`needs`). Con la protección de ramas, el PR tampoco se puede integrar |
| Después de desplegar en producción | `Deploy cloud (AWS EKS)`: *smoke* por el NLB público | El job falla, la alarma `logifast-envios-aceptacion-fallida` lo registra en CloudWatch y no se reportan métricas de éxito |

**Demostración de bloqueo** (rama temporal, nunca integrar):
1. En `deploy/k8s/base/istio.yaml`, cambiar el `prefix` del VirtualService a `/api/envio-roto`.
2. Abrir un PR a `develop`.
3. Resultado esperado:
   - `Kubernetes (validación en kind)` en rojo: la verificación o AC-01 reciben 404 por el gateway.
   - `Deploy cloud (AWS EKS)` no corre.
   - El merge queda bloqueado.
4. Capturar, cerrar el PR y borrar la rama.

## Políticas de GitHub

**Protección de ramas** (`develop` y `main`, `scripts/configure-branch-protection.sh`):
- PR obligatorio con 1 aprobación; las aprobaciones se anulan con commits nuevos.
- Checks obligatorios del pipeline; la rama debe estar al día.
- Conversaciones resueltas.
- Sin bypass, sin force-push y sin borrado.

> El job de imagen ahora se llama `Imagen Docker (build + escaneo + publicación)`. En las reglas hay que reemplazar el check antiguo `Imagen Docker (build + escaneo)`; si no, los PR quedan esperando un check que ya no existe.

**Aprobación para desplegar en producción** (environment `production`). El job `Deploy cloud (AWS EKS)` usa `environment: production`. GitHub pausa el job hasta que un revisor lo aprueba, aunque todos los controles estén en verde.

Configuración (una vez, con una cuenta administradora): *Settings* → *Environments* → **New environment** → `production`:
1. ☑ **Required reviewers**: agregar a `rocio-mino` y `martin-silvab`.
2. ☑ **Prevent self-review**: quien lanzó el despliegue no puede aprobarlo.
3. **Deployment branches and tags** → *Selected branches and tags* → agregar `main`.
4. *Save protection rules*.

Además, el `if` del job exige `refs/heads/main`. Así producción solo recibe código que pasó por `develop`, por un PR aprobado hacia `main` y por la aprobación del environment.

```mermaid
flowchart LR
  f[feature/*] -- PR + 1 aprobación + checks --> d[develop]
  d -- PR + 1 aprobación + checks --> m[main]
  m --> ci[Controles + pre-producción + aceptación]
  ci --> ap{{Aprobación environment production}}
  ap --> eks[Deploy EKS + aceptación + CloudWatch]
```

La política CMP-10 de `scripts/audit-compliance.py` verifica en cada ejecución que el job de producción mantenga el environment, la restricción a `main`, las pruebas de aceptación y la verificación de CloudWatch.
