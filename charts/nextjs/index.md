---
layout: default
title: nextjs
---

# Next.js on Kubernetes

Deploy a **user-built Node.js application image**. Helm does not install or upgrade the `next` dependency, run `next build`, or configure a cache backend. Set `web.image` to the immutable image you built and tested. This chart targets a running server, not a static export.

```yaml
web:
  image: registry.example.com/team/site:git-abc123
  containerPort: 3000
  service:
    port: 80
  env:
    HOSTNAME: "0.0.0.0"
    PORT: "3000"
  readinessProbe:
    enabled: true
    httpGet:
      endpoint: /healthz   # provide a cheap unauthenticated route in your app
```

Install the image with the values above:

```bash
helm upgrade --install site oci://ghcr.io/icoretech/charts/nextjs \
  --version 2.0.0 -f values.yaml
```

For `output: 'standalone'`, ship `.next/standalone`, `.next/static`, and `public` (if used), and start `node server.js`. The container port tells Kubernetes where to send traffic; it does not change the process's listener. `NEXT_PUBLIC_*` referenced by client code is inlined during **build**, not changed by installing a Helm ConfigMap. Keep secrets in existing Secrets via `web.extraEnvFrom`; roll the pods after rotating external references.

## Caching: what does the PVC actually share?

**By default each Next.js instance has its own cache.** A Service, sticky sessions, an HPA, or a `ReadWriteMany` mount does not make cache invalidation cluster-wide. Based on Next.js **16.5.1** ([self-hosting guide](https://github.com/vercel/next.js/blob/v16.5.1/docs/01-app/02-guides/self-hosting.mdx), [filesystem implementation](https://github.com/vercel/next.js/blob/v16.5.1/packages/next/src/server/lib/incremental-cache/file-system-cache.ts)):

| Requirement | What to configure |
|---|---|
| Per-pod caching is acceptable | Leave `web.cachePersistentVolume.enabled: false`. Local memory and the writable container filesystem are not durable. For a writable cache directory scoped to the pod, mount an `emptyDir` with `web.extraVolumes` / `web.extraVolumeMounts`. |
| Persist files under `.next/cache` | Enable `web.cachePersistentVolume` (or mount an existing PVC). This can preserve fetch-cache files and optimized images. It does **not** persist in-process state or every generated response: ISR output is also stored under `.next/server`. Do not mount an empty volume over `.next` or `.next/server`: that hides the built application. |
| Consistent ISR / Data Cache across replicas | In **the application**, configure `cacheHandler: require.resolve('./cache-handler.js')` and `cacheMaxMemorySize: 0`. Implement the handler against shared storage, including tag invalidation visible to every replica. Ship its code and dependencies with the image. Pointing pods at Redis or a shared PVC alone does none of this. |
| Cache Components (`'use cache'` / `'use cache: remote'`) | These use the separate [`cacheHandlers`](https://github.com/vercel/next.js/blob/v16.5.1/docs/01-app/03-api-reference/05-config/01-next-config-js/cacheHandlers.mdx) API. Without a configured handler even `remote` uses an in-process LRU. Configure the relevant `default` or `remote` handler, store entries and tags centrally, and coordinate updates (including `refreshTags`). |

Scope shared entries by app, environment and compatible build; do not share one cache indiscriminately between staging, production and overlapping releases. Verify with two **individual pods**: warm a route on both, revalidate on one, and read it from the other, accounting for the app's stale-while-revalidate policy. A load-balanced request to the same pod twice is not a cache coordination test.

## Replicas, storage and upgrades

- Build once and run the same image on every replica. For rolling versions, set `deploymentId` in `next.config.js` at build time and keep old immutable assets available. If using Server Actions across builds, provide a consistent `NEXT_SERVER_ACTIONS_ENCRYPTION_KEY` to **`next build`** from your build secret store, not just at pod startup.
- `ReadWriteOnce` limits writable attachment to **one node**, not one pod. Even one desired replica can overlap during a rolling update. For a single-writer volume on a CSI driver that cannot multi-attach, choose `web.updateStrategy.type: Recreate` and allow downtime. For chart-managed writable claims with multiple replicas (including HPA maximum), use RWX-capable storage. For an existing claim, verify the actual access mode yourself. `web.dataVolume` is independent of Next.js caching.
- `web.hpa.enabled` hands replica management to the HPA; `web.replicaCount` becomes its minimum. Set a metric and the corresponding container resource requests for percentage utilization. `hpa.memory: 256Mi` is average memory per pod; an integer means percentage of the memory request. The `http_requests` Pods metric needs a custom metrics adapter. When first enabling HPA, Kubernetes may briefly reset the deployment to one replica while ownership changes.
- Use `startupProbe` for slow starts, `readinessProbe` to remove pods from traffic, and a lightweight `livenessProbe` that does not restart healthy pods on an external dependency outage. Each uses `httpGet.endpoint`; there is no built-in `/api/hc`. `terminationGracePeriodSeconds` includes any `web.lifecycle.preStop` delay: leave time for SIGTERM, in-flight requests and `after()` work. Ensure Node receives the signal. For streamed responses disable buffering at the ingress/CDN and preserve `Cache-Control` and `Vary` semantics.
- For a non-root image, match `web.podSecurityContext.fsGroup` and/or filesystem ownership to its runtime UID/GID. A read-only root filesystem needs writable paths for the features your build uses; just mounting `.next/cache` is not sufficient for filesystem-backed ISR.

### From chart 1.2.x

1. Set `web.image` explicitly (the old `nginx:latest` default was not a Next.js app). There is no chart `appVersion`: the application and its framework version belong to your image. Without `web.containerPort`, the listener port still defaults to `web.service.port`.
2. **Check PVCs before upgrading.** Older versions used `existingClaim` as a **PV name** on a chart-managed PVC. To preserve that same PVC and binding, move the old value to `volumeName` and clear `existingClaim`. In 2.x `existingClaim` means a **PVC** to mount without creating one. Do not switch a chart-managed claim to external ownership in place: Helm can delete resources removed during upgrade. Check reclaim policy, backups and PVC ownership first. Do not casually disable persistence on an existing release.
3. Review any previously ignored `web.lifecycle`, `service.annotations`, HPA settings, or overridden default environment variables: they now take effect. For PDBs specify exactly one of `minAvailable` or `maxUnavailable`. Explicit `terminationGracePeriodSeconds: 0` now really disables graceful termination; omit it for the 30-second default. Merge new defaults with your overrides (`helm upgrade --reset-values -f ...`).

## Gateway API HTTPRoute example

```yaml
web:
  httpRoute:
    enabled: true
    parentRefs:
      - name: shared-gateway
        namespace: infra
        sectionName: http
    hostnames:
      - nextjs.example.com
```

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| fullnameOverride | string | `""` |  |
| nameOverride | string | `""` |  |
| web.affinity | object | `{}` |  |
| web.cachePersistentVolume | object | `{"accessModes":["ReadWriteOnce"],"annotations":{},"enabled":false,"existingClaim":"","mountPath":"/app/.next/cache","size":"1Gi","storageClass":"","volumeMode":"","volumeName":""}` | Optional filesystem persistence, NOT distributed ISR or Cache Components storage. See Caching in the README. |
| web.cachePersistentVolume.existingClaim | string | `""` | Mount this existing PVC in the release namespace; Helm does not create or own it. |
| web.cachePersistentVolume.volumeName | string | `""` | Optional PV name to bind the chart-managed PVC to (not a PVC name). |
| web.containerPort | string | `nil` | Container listener port. Null uses web.service.port for compatibility. Configure the image to listen here. |
| web.dataVolume | object | `{"accessModes":["ReadWriteOnce"],"annotations":{},"enabled":false,"existingClaim":"","mountPath":"/app/data","size":"1Gi","storageClass":"","volumeMode":"","volumeName":""}` | Optional application data volume, independent of Next.js caching. Uses the same PVC options as cachePersistentVolume. |
| web.env | object | `{}` |  |
| web.extraContainers | list | `[]` |  |
| web.extraEnvFrom | list | `[]` |  |
| web.extraEnvs | list | `[]` |  |
| web.extraVolumeMounts | list | `[]` | Extra mounts on the application container. Do not mount over built server code. |
| web.extraVolumes | list | `[]` | Additional pod volumes, for example an emptyDir for writable, per-pod cache files. |
| web.hpa.cpu | string | `nil` | Target CPU utilization as a percentage of requested CPU. |
| web.hpa.enabled | bool | `false` |  |
| web.hpa.maxReplicas | int | `10` |  |
| web.hpa.memory | string | `nil` | Memory quantity per pod (e.g. 256Mi); an integer retains legacy percentage-of-request semantics. |
| web.hpa.requests | string | `nil` | Average http_requests per pod. Requires a custom metrics adapter. |
| web.httpRoute.annotations | object | `{}` |  |
| web.httpRoute.enabled | bool | `false` |  |
| web.httpRoute.hostnames | list | `[]` |  |
| web.httpRoute.matches[0].path.type | string | `"PathPrefix"` |  |
| web.httpRoute.matches[0].path.value | string | `"/"` |  |
| web.httpRoute.parentRefs | list | `[]` |  |
| web.image | string | `""` | Required application image. Build once and deploy the same immutable image on every replica. |
| web.imagePullPolicy | string | `"IfNotPresent"` |  |
| web.imagePullSecrets | string | `""` | Name of one existing pull Secret, or a Kubernetes list of name references. |
| web.ingress.annotations | object | `{}` |  |
| web.ingress.enabled | bool | `false` |  |
| web.ingress.hosts | list | `[]` |  |
| web.ingress.ingressClassName | string | `"nginx"` |  |
| web.ingress.tls | list | `[]` |  |
| web.initContainers | list | `[]` |  |
| web.lifecycle | object | `{}` |  |
| web.livenessProbe.enabled | bool | `false` |  |
| web.livenessProbe.failureThreshold | int | `2` |  |
| web.livenessProbe.httpGet.endpoint | string | `"/api/hc?source=livenessProbe"` |  |
| web.livenessProbe.httpGet.httpHeaders | list | `[]` |  |
| web.livenessProbe.initialDelaySeconds | int | `0` |  |
| web.livenessProbe.periodSeconds | int | `10` |  |
| web.livenessProbe.successThreshold | int | `1` |  |
| web.livenessProbe.timeoutSeconds | int | `5` |  |
| web.nodeSelector | object | `{}` |  |
| web.podAnnotations | object | `{}` |  |
| web.podDisruptionBudget.enabled | bool | `false` |  |
| web.podDisruptionBudget.maxUnavailable | string | `nil` |  |
| web.podDisruptionBudget.minAvailable | string | `nil` |  |
| web.podLabels | object | `{}` |  |
| web.podSecurityContext | object | `{}` |  |
| web.readinessProbe.enabled | bool | `false` |  |
| web.readinessProbe.failureThreshold | int | `2` |  |
| web.readinessProbe.httpGet.endpoint | string | `"/api/hc?source=readinessProbe"` |  |
| web.readinessProbe.httpGet.httpHeaders | list | `[]` |  |
| web.readinessProbe.initialDelaySeconds | int | `0` |  |
| web.readinessProbe.periodSeconds | int | `10` |  |
| web.readinessProbe.successThreshold | int | `1` |  |
| web.readinessProbe.timeoutSeconds | int | `5` |  |
| web.replicaCount | int | `1` |  |
| web.resources | object | `{}` |  |
| web.runtimeClassName | string | `nil` |  |
| web.secretEnv | object | `{}` |  |
| web.securityContext | object | `{}` |  |
| web.service.annotations | object | `{}` |  |
| web.service.enabled | bool | `true` |  |
| web.service.nodePort | string | `nil` |  |
| web.service.port | int | `3000` |  |
| web.service.type | string | `"ClusterIP"` |  |
| web.startupProbe | object | `{"enabled":false,"failureThreshold":30,"httpGet":{"endpoint":"/","httpHeaders":[]},"initialDelaySeconds":0,"periodSeconds":5,"successThreshold":1,"timeoutSeconds":3}` | Optional HTTP probe to delay readiness and liveness during a slow startup. |
| web.terminationGracePeriodSeconds | int | `30` | Grace period for preStop and graceful server shutdown, in seconds. |
| web.tolerations | list | `[]` |  |
| web.updateStrategy.rollingUpdate.maxSurge | int | `1` |  |
| web.updateStrategy.rollingUpdate.maxUnavailable | int | `0` |  |
| web.updateStrategy.type | string | `"RollingUpdate"` |  |
