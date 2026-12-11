#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
CHART="$ROOT"
OUT=$(mktemp)
trap 'rm -f "$OUT"' EXIT

helm template t "$CHART" -f "$ROOT/ci/render/prune-valid-values.yaml" >"$OUT"

if ! rg -q 'name: PRUNE' "$OUT"; then
  echo "expected provision job to receive PRUNE env when provision.prune=true" >&2
  sed -n '1,220p' "$OUT" >&2
  exit 1
fi

helm template t "$CHART" -f "$ROOT/ci/render/headersfrom-values.yaml" >"$OUT"

if ! rg -q '"headersFrom":\[\{"secretRef":\{"name":"metamcp-remote-headers"\}\}\]' "$OUT"; then
  echo "expected provision.json to preserve headersFrom secret refs for remote servers" >&2
  sed -n '1,220p' "$OUT" >&2
  exit 1
fi

helm template t "$CHART" -f "$ROOT/ci/render/urlfrom-values.yaml" >"$OUT"

if ! rg -q '"urlFrom":\[\{"secretRef":\{"name":"metamcp-remote-url"\}\}\]' "$OUT"; then
  echo "expected provision.json to preserve urlFrom secret refs for remote servers" >&2
  sed -n '1,220p' "$OUT" >&2
  exit 1
fi

helm template t "$CHART" -f "$ROOT/ci/namespace-server-active-values.yaml" >"$OUT"

if ! rg -q '"active":false,"name":"billing-sandbox"' "$OUT"; then
  echo "expected provision.json to preserve namespace server objects with active=false" >&2
  sed -n '1,220p' "$OUT" >&2
  exit 1
fi

if ! rg -q '"billing-production"' "$OUT"; then
  echo "expected provision.json to preserve namespace server objects with active=false" >&2
  sed -n '1,220p' "$OUT" >&2
  exit 1
fi

helm template t "$CHART" --show-only templates/ingress.yaml \
  --set ingress.enabled=true \
  --set ingress.className=nginx \
  --set ingress.hosts[0].host=metamcp.example.com \
  --set ingress.localePrefixes[0]=de >"$OUT"

if ! rg -F -q 'nginx.ingress.kubernetes.io/configuration-snippet' "$OUT"; then
  echo "expected nginx ingress to receive tRPC rewrite snippet" >&2
  exit 1
fi

if ! rg -F -q 'rewrite ^/de/trpc/(frontend\..*) /de/trpc/frontend/$1 break;' "$OUT"; then
  echo "expected nginx ingress to rewrite configured locale tRPC short path" >&2
  exit 1
fi

helm template t "$CHART" --show-only templates/ingress.yaml \
  --set ingress.enabled=true \
  --set ingress.className=traefik \
  --set ingress.hosts[0].host=metamcp.example.com >"$OUT"

if rg -F -q 'trpc-short-path-rewrite' "$OUT"; then
  echo "expected traefik rewrite to stay disabled when traefik.io Middleware API is unavailable" >&2
  exit 1
fi

helm template t "$CHART" --api-versions traefik.containo.us/v1alpha1/Middleware --show-only templates/ingress.yaml \
  --set ingress.enabled=true \
  --set ingress.className=traefik \
  --set ingress.hosts[0].host=metamcp.example.com >"$OUT"

if rg -F -q 'trpc-short-path-rewrite' "$OUT"; then
  echo "expected traefik rewrite to ignore legacy traefik.containo.us Middleware API" >&2
  exit 1
fi


helm template t "$CHART" --api-versions traefik.io/v1alpha1/Middleware --show-only templates/ingress.yaml --show-only templates/traefik-middleware.yaml \
  --set ingress.enabled=true \
  --set ingress.className=traefik \
  --set ingress.hosts[0].host=metamcp.example.com \
  --set ingress.localePrefixes[0]=de >"$OUT"

if ! rg -F -q 'kind: Middleware' "$OUT"; then
  echo "expected traefik ingress to render tRPC rewrite middleware" >&2
  exit 1
fi

if ! rg -F -q 'traefik.ingress.kubernetes.io/router.middlewares: default-t-metamcp-trpc-short-path-rewrite@kubernetescrd' "$OUT"; then
  echo "expected traefik ingress to reference generated middleware" >&2
  exit 1
fi

if ! rg -F -q 'regex: "^(/(?:de))?/trpc/(frontend\\..*)$"' "$OUT"; then
  echo "expected traefik middleware to preserve locale prefix capture" >&2
  exit 1
fi

if ! rg -F -q 'replacement: "$1/trpc/frontend/$2"' "$OUT"; then
  echo "expected traefik middleware to expand backend tRPC path" >&2
  exit 1
fi

helm template t "$CHART" --api-versions traefik.io/v1alpha1/Middleware --show-only templates/ingress.yaml \
  --set ingress.enabled=true \
  --set ingress.className=traefik \
  --set ingress.hosts[0].host=metamcp.example.com \
  --set-string 'ingress.annotations.traefik\.ingress\.kubernetes\.io/router\.middlewares=auth@kubernetescrd' >"$OUT"

if ! rg -F -q 'traefik.ingress.kubernetes.io/router.middlewares: default-t-metamcp-trpc-short-path-rewrite@kubernetescrd,auth@kubernetescrd' "$OUT"; then
  echo "expected traefik ingress to preserve existing middlewares" >&2
  exit 1
fi

helm template t "$CHART" --api-versions traefik.io/v1alpha1/Middleware --show-only templates/ingress.yaml --show-only templates/traefik-middleware.yaml \
  --set ingress.enabled=true \
  --set ingress.className=traefik-public \
  --set ingress.hosts[0].host=metamcp.example.com \
  --set ingress.rewriteTrpcShortPathController=traefik >"$OUT"

if ! rg -F -q 'traefik.ingress.kubernetes.io/router.middlewares: default-t-metamcp-trpc-short-path-rewrite@kubernetescrd' "$OUT"; then
  echo "expected explicit traefik rewrite controller to ignore custom IngressClass names" >&2
  exit 1
fi

helm template t "$CHART" --api-versions traefik.io/v1alpha1/Middleware \
  --set ingress.enabled=true \
  --set ingress.className=traefik \
  --set ingress.hosts[0].host=metamcp.example.com \
  --set ingress.rewriteTrpcShortPath=false >"$OUT"

if rg -F -q 'trpc-short-path-rewrite' "$OUT"; then
  echo "expected rewriteTrpcShortPath=false to suppress generated rewrite middleware" >&2
  exit 1
fi

# The image waits on POSTGRES_* itself; never mask a Secret's DATABASE_URL or
# wait on a non-existent bundled Service in external mode.
helm template t "$CHART" -f "$ROOT/ci/render/external-db-values.yaml" --show-only templates/deployment.yaml >"$OUT"
if rg -q 'wait-db|name: (DATABASE_URL|PGHOST|POSTGRES_HOST|PGPASSWORD)' "$OUT"; then
  echo 'unexpected bundled database wiring in external mode' >&2
  exit 1
fi
rg -q '^        checksum/envfrom-secret-metamcp-external-db: "missing"$' "$OUT"
rg -q 'name: metamcp-external-db' "$OUT"
rg -q 'containerPort: 12008$' "$OUT"
rg -q 'startupProbe:' "$OUT"
helm template t "$CHART" -f "$ROOT/ci/render/external-db-values.yaml" --show-only templates/service.yaml >"$OUT"
rg -q 'port: 8080$' "$OUT"
rg -q 'targetPort: http$' "$OUT"

helm template t "$CHART" --show-only templates/deployment.yaml >"$OUT"
rg -q 'name: wait-db' "$OUT"
rg -q 'name: DATABASE_URL' "$OUT"
helm template t "$CHART" --show-only templates/deployment.yaml \
  --set 'extraEnv[0].name=DATABASE_URL,extraEnv[0].valueFrom.secretKeyRef.name=db,extraEnv[0].valueFrom.secretKeyRef.key=url' >"$OUT"
if rg -q 'name: wait-db' "$OUT" || [[ $(grep -c 'name: DATABASE_URL' "$OUT") != 1 ]]; then
  echo 'explicit DATABASE_URL should override bundled database wiring' >&2
  exit 1
fi

helm template t "$CHART" --api-versions traefik.io/v1alpha1/Middleware --show-only templates/ingress.yaml --show-only templates/gatewayapi-httproute.yaml \
  --set ingress.enabled=true,ingress.className=traefik,ingress.mapBackendPaths=false,gatewayAPI.enabled=true,gatewayAPI.mapBackendPaths=false \
  --set 'gatewayAPI.hosts[0]=metamcp.example.com,gatewayAPI.parents[0].name=gateway' >"$OUT"
if rg -q 'port: 12009|number: 12009|trpc-short-path-rewrite' "$OUT"; then
  echo 'frontend-only routes must not forward to the backend port' >&2
  exit 1
fi
