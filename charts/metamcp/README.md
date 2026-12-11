# MetaMCP Helm Chart

> DEPRECATION NOTICE
>
> The [upstream MetaMCP repository](https://github.com/metatool-ai/metamcp) is archived, and iCoreTech no longer maintains this chart. Avoid new deployments and plan to migrate existing installations.

Deploys MetaMCP and a declarative provisioning system that:

- Aggregates many MCP servers behind a single endpoint (namespace) for clients.
- Optionally deploys your HTTP/SSE MCP servers as Pods and auto‑registers them as remote servers in MetaMCP.
- Can also register remote URLs you host elsewhere (no Pod created here).
- Can run STDIO servers inside MetaMCP itself when configured (ensure required runtimes exist in the MetaMCP image).

In short: this chart both installs MetaMCP and can pre‑configure it (servers → namespaces → endpoints) from values.yaml. No manual clicking or ad‑hoc scripts required.

## Upstream image

The chart uses the official `ghcr.io/metatool-ai/metamcp` image. The [upstream repository](https://github.com/metatool-ai/metamcp) is archived; [2.4.22](https://github.com/metatool-ai/metamcp/releases/tag/v2.4.22) is its last published release. The upstream `2.5.x` Git tags do not have corresponding versioned images in that registry. This chart does not substitute a fork or a development build.

## Endpoints

- Frontend (dashboard): `http://<service>:12008` by default. Change `service.port` to expose a different port; the pod still listens on `12008`.
- Backend (internal): `http://<service>:12009`
- MCP endpoint examples after provisioning namespace `lab`:
  - SSE: `http://<service>:12008/metamcp/lab/sse`
  - Streamable HTTP: `http://<service>:12008/metamcp/lab/mcp`

## Ingress tRPC routing

MetaMCP's browser client calls `/trpc/<procedure>`, while the backend Express router is mounted at `/trpc/frontend/<procedure>`. The chart maps backend routes (`/metamcp`, `/trpc`, `/api`) to port `12009` and, by default, rewrites tRPC short paths for supported standard Ingress controllers:

- `ingress.className: nginx` injects an `nginx.ingress.kubernetes.io/configuration-snippet` unless you provide one yourself.
- `ingress.className: traefik` renders a `traefik.io/v1alpha1` `Middleware` with `replacePathRegex` and adds it to `traefik.ingress.kubernetes.io/router.middlewares` only when Helm discovers `traefik.io/v1alpha1/Middleware` in the target cluster. This requires Traefik's Kubernetes Ingress provider and Kubernetes CRD provider; it is not an IngressRoute or Gateway API HTTPRoute rewrite.

Set `ingress.rewriteTrpcShortPathController: nginx` or `traefik` when your IngressClass has a custom name. The explicit `traefik` mode is still gated on the `traefik.io/v1alpha1/Middleware` API so upgrades do not fail on clusters without that CRD. Set `ingress.rewriteTrpcShortPath: false` only when you provide equivalent ingress-controller rewrite behavior yourself. Set `ingress.localePrefixes` when localized backend paths such as `/de/trpc/...` should be routed and rewritten directly to the backend.

Set `ingress.mapBackendPaths: false` or `gatewayAPI.mapBackendPaths: false` to send requests through the frontend instead of installing direct backend routes. The image's Next.js server proxies `/trpc/<procedure>` to `/trpc/frontend/<procedure>` itself. Frontend-only Ingress routing skips chart-generated tRPC rewrites to avoid rewriting the path twice.

## Install

```bash
helm upgrade --install metamcp icoretech/metamcp \
  -n metamcp --create-namespace \
  --set-string auth.betterAuthSecret="${METAMCP_AUTH_SECRET:?set to your stable random secret}" \
  --set env.APP_URL=http://metamcp-metamcp.metamcp.svc.cluster.local:12008
```

Notes
- PostgreSQL is bundled by default. Set `postgres.enabled: false` for an external database (see below).
- Supply a stable `BETTER_AUTH_SECRET` using `auth.betterAuthSecret` or an existing Secret via `extraEnv`/`extraEnvFrom`. Reuse it across upgrades. Set `env.APP_URL` to the public origin when users access the dashboard externally.
- Pod rollouts on change: the chart annotates the MetaMCP Deployment with checksums of the base ConfigMap/Secret and every `extraEnvFrom` Secret/ConfigMap it references (looked up at render time). When those objects change and Helm/Flux reconciles, Pods restart to pick up new values.

### External PostgreSQL and startup

The [image entrypoint](https://github.com/metatool-ai/metamcp/blob/v2.4.22/docker-entrypoint.sh) first runs `pg_isready` using `POSTGRES_HOST`, `POSTGRES_PORT` and `POSTGRES_USER`. It then runs migrations using `DATABASE_URL`. Setting just the URL does **not** change the host it waits for. Point both at the same database. For example:

```yaml
postgres:
  enabled: false
env:
  POSTGRES_HOST: db.example.com
  POSTGRES_PORT: "5432"
  POSTGRES_USER: metamcp
extraEnv:
  - name: DATABASE_URL
    valueFrom:
      secretKeyRef:
        name: metamcp-db
        key: connection-uri
```

Alternatively, put all four keys in a Secret referenced by `extraEnvFrom`. With bundled PostgreSQL disabled, the chart does not inject bundled credentials or a bundled-database init container. The default startup probe gives the image five minutes to check the database, run migrations, and start both listeners before liveness checks take over. Increase `startupProbe.failureThreshold` for slower upgrades.

## Provisioning model

Declare everything under `provision.*`:

- Servers:
  - `type: STDIO` → MetaMCP spawns the process inside its container using `command` + `args` (+ optional `env`). Ensure the MetaMCP image contains the required runtime (e.g., Node/PNPM/NPM or Python/uv).
  - `type: STREAMABLE_HTTP` or `SSE`:
    - remote: provide `url` or `urlFrom` (no Pod is created here) + optional `bearerToken`/`headers`.
    - deploy: provide one of `node`/`python`/`image` and optionally `port` (defaults to `3001`);
      the chart creates a Deployment/Service and auto‑derives the URL for registration.
- Namespaces: group servers by name.
- Endpoints: expose a namespace. MetaMCP serves both SSE and Streamable HTTP for each endpoint; no transport field is required.

Example

```yaml
auth:
  betterAuthSecret: dev-secret
env:
  APP_URL: http://metamcp-metamcp.<namespace>.svc.cluster.local:12008

users:
  - email: admin@example.com
    name: Admin
    passwordFrom:
      secretKeyRef:
        name: metamcp-admin-credentials
        key: password

provision:
  enabled: true
  servers:
    # STDIO executed by MetaMCP
    - name: stdio-everything
      type: STDIO
      command: "npx"
      args: ["-y","@modelcontextprotocol/server-everything","stdio"]

    # Streamable HTTP & SSE servers deployed by this chart and auto-registered
    - name: http-everything
      type: STREAMABLE_HTTP
      port: 3001
      node:
        package: "@modelcontextprotocol/server-everything"
        version: "latest"
        args: ["streamableHttp","--port","3001"]
    - name: sse-everything
      type: SSE
      port: 3001
      node:
        package: "@modelcontextprotocol/server-everything"
        version: "latest"
        args: ["sse","--port","3001"]

  namespaces:
    - name: lab
      description: "Sandbox tools"
      servers: ["stdio-everything","http-everything","sse-everything"]

  endpoints:
    - name: lab
      namespace: lab
      description: "Public lab endpoint"
      transport: SSE
      # Optional auth controls (match UI):
      enableApiKeyAuth: true
      useQueryParamAuth: false
      enableOauth: false
```

## User seeding (required when provisioning is enabled)

Provisioning authenticates using the first user in the bootstrap config.

When `provision.enabled: true`, you must provide either:
- `users[].password` (dev-only), or
- `users[].passwordFrom.secretKeyRef` (recommended).

The chart can also generate an API key for that user and store it in a Secret named like `<release>-metamcp-apikey-<email-slug>`.

```yaml
disablePublicSignup: true
users:
  - email: admin@example.com
    name: Admin
    passwordFrom:
      secretKeyRef:
        name: metamcp-admin-credentials
        key: password
    createApiKey: true
    apiKeyName: cli
```

### Reconciliation modes (Flux/Helm upgrades)

By default the provisioning job runs after every Helm install and upgrade and will upsert Namespaces/Endpoints to match values. You can tune this behavior:

- `provision.runOnUpgrade` (bool, default `true`)
  - `true`: run provisioning on every Helm upgrade (continuous upsert)
  - `false`: run only on initial install (post-install). Upgrades do not re-run provisioning

- `provision.updateExisting` (bool, default `true`)
  - `true`: update existing Namespaces (description + membership) and Endpoints when names already exist
  - `false`: create-only; existing objects are left untouched (good for “seed once, then manage via UI”)

- `provision.prune` (bool, default `false`)
  - `true`: delete previously chart-managed servers, namespaces, and endpoints that are no longer present in values
  - requires `provision.runOnUpgrade=true` and `provision.updateExisting=true`
  - managed objects are tracked in a Kubernetes ConfigMap so UI-created objects are not pruned just because their names are absent from Helm values
  - prune also deletes orphan MetaMCP-generated `<endpoint>-endpoint` server rows when the matching endpoint no longer exists

Notes
- Servers are created by name and updated in place when `provision.updateExisting=true`
- Namespace server refs can be either a bare server name or an object like `{ name: billing-production, active: false }` when you want Helm to keep the server configured but disabled in that namespace
- With `provision.prune=false`, removing items from values does not delete them in MetaMCP; the chart only records them as previously managed so a later declarative prune run can remove them safely
- With `provision.prune=true`, the job prunes only the objects that this chart previously managed; it does not sweep arbitrary UI-created objects by name

Examples

Continuous upsert (Git is the source of truth):

```yaml
provision:
  enabled: true
  runOnUpgrade: true
  updateExisting: true
```

Continuous upsert with prune:

```yaml
provision:
  enabled: true
  runOnUpgrade: true
  updateExisting: true
  prune: true
```

Seed once, keep UI changes later:

```yaml
provision:
  enabled: true
  runOnUpgrade: false
  updateExisting: false
```

Provisioning authentication

- The provisioning Job authenticates using the first entry in `users` (email/password).
- In production you must set `users[0]`. The jobs mirror the signed session cookie to the in‑cluster host to perform admin tRPC calls.
- API keys are for endpoint/client auth; they are not used for admin tRPC.

### STDIO examples

Inline env (awsdocs):

```yaml
provision:
  enabled: true
  servers:
    - name: awsdocs
      type: STDIO
      command: "uvx"
      args: ["awslabs.aws-documentation-mcp-server@latest"]
      env:
        FASTMCP_LOG_LEVEL: "ERROR"
        AWS_DOCUMENTATION_PARTITION: "aws"
```

Secret-backed env (figma):

```yaml
provision:
  enabled: true
  servers:
    - name: figma
      type: STDIO
      command: "npx"
      args: ["-y", "figma-developer-mcp", "--stdio"]
      envFrom:
        - secretRef:
            name: figma-mcp-env
```

Secret-backed remote headers (Airbroke):

```yaml
provision:
  enabled: true
  servers:
    - name: airbroke-example
      type: STREAMABLE_HTTP
      url: https://errors.example.com/api/mcp
      headersFrom:
        - secretRef:
            name: metamcp-remote-headers
```

Secret-backed remote URL (Windmill):

```yaml
provision:
  enabled: true
  servers:
    - name: automation-remote
      type: SSE
      urlFrom:
        - secretRef:
            name: metamcp-remote-url
```

Namespace-scoped inactive server:

```yaml
provision:
  enabled: true
  namespaces:
    - name: workspace
      servers:
        - name: billing-sandbox
          active: false
        - billing-production
```

## Configuration reference

<!-- markdownlint-disable MD013 -->
## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| affinity | object | `{}` |  |
| auth.betterAuthSecret | string | `""` |  |
| autoscaling.enabled | bool | `false` |  |
| autoscaling.maxReplicas | int | `5` |  |
| autoscaling.minReplicas | int | `1` |  |
| autoscaling.targetCPUUtilizationPercentage | int | `80` |  |
| autoscaling.targetMemoryUtilizationPercentage | string | `nil` |  |
| disablePublicSignup | bool | `false` |  |
| env | object | `{}` |  |
| extraEnv | list | `[]` |  |
| extraEnvFrom | list | `[]` |  |
| fullnameOverride | string | `""` |  |
| gatewayAPI.enabled | bool | `false` |  |
| gatewayAPI.hosts | list | `[]` |  |
| gatewayAPI.mapBackendPaths | bool | `true` |  |
| image.pullPolicy | string | `"IfNotPresent"` |  |
| image.repository | string | `"ghcr.io/metatool-ai/metamcp"` |  |
| image.tag | string | `""` |  |
| imagePullSecrets | list | `[]` | imagePullSecrets allows pulling the MetaMCP image from private registries. Example: imagePullSecrets:   - name: regcred |
| ingress.annotations | object | `{}` |  |
| ingress.className | string | `""` |  |
| ingress.enabled | bool | `false` |  |
| ingress.hosts[0].host | string | `"metamcp.local"` |  |
| ingress.hosts[0].paths[0].path | string | `"/"` |  |
| ingress.hosts[0].paths[0].pathType | string | `"ImplementationSpecific"` |  |
| ingress.localePrefixes | list | `[]` | Locale prefixes whose backend paths should be routed and rewritten too, e.g. ["en", "de"]. |
| ingress.mapBackendPaths | bool | `true` | Also map backend routes (/metamcp, /trpc, /api) to port 12009 by default. |
| ingress.rewriteTrpcShortPath | bool | `true` | Rewrite frontend tRPC short paths such as /trpc/frontend.logs.get to the backend route /trpc/frontend/frontend.logs.get. Supported controllers are nginx and Traefik standard Ingress. Traefik rewrite rendering requires Helm to discover traefik.io/v1alpha1/Middleware. Set rewriteTrpcShortPathController when your IngressClass is not literally nginx or traefik. |
| ingress.rewriteTrpcShortPathController | string | `"auto"` | tRPC short-path rewrite controller mode: auto, nginx, or traefik. The traefik mode renders a traefik.io Middleware only when that API is available and attaches it to this standard Ingress; it does not apply to Traefik IngressRoute or Gateway API HTTPRoute resources. |
| ingress.tls | list | `[]` |  |
| nameOverride | string | `""` |  |
| nodeSelector | object | `{}` |  |
| podAnnotations | object | `{}` |  |
| podLabels | object | `{}` |  |
| podSecurityContext | object | `{}` |  |
| postgres.auth.database | string | `"metamcp"` |  |
| postgres.auth.password | string | `"metamcp"` |  |
| postgres.auth.username | string | `"metamcp"` |  |
| postgres.enabled | bool | `true` |  |
| postgres.image | string | `"postgres:16"` |  |
| postgres.persistence.enabled | bool | `false` |  |
| postgres.persistence.size | string | `"1Gi"` |  |
| postgres.persistence.storageClassName | string | `""` |  |
| provision.enabled | bool | `false` |  |
| provision.endpoints | list | `[]` |  |
| provision.namespaces | list | `[]` |  |
| provision.prune | bool | `false` |  |
| provision.runOnUpgrade | bool | `true` |  |
| provision.servers | list | `[]` |  |
| provision.updateExisting | bool | `true` |  |
| replicaCount | int | `1` |  |
| resources | object | `{}` |  |
| securityContext | object | `{}` |  |
| service.port | int | `12008` | Public Service port for the frontend. The image listens on 12008; 12009 is reserved for the backend. |
| service.type | string | `"ClusterIP"` |  |
| serviceAccount.annotations | object | `{}` |  |
| serviceAccount.automount | bool | `true` |  |
| serviceAccount.create | bool | `true` |  |
| serviceAccount.name | string | `""` |  |
| startupProbe | object | `{"failureThreshold":60,"httpGet":{"path":"/health","port":"http"},"periodSeconds":5,"timeoutSeconds":3}` | Allow database checks and migrations to finish before liveness checks begin. Set to null to disable. |
| tolerations | list | `[]` |  |
| users | list | `[]` |  |
<!-- markdownlint-enable MD013 -->
