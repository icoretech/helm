#!/usr/bin/env bash
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
fixture="$chart/ci/install-values.yaml"
helm lint "$chart" -f "$fixture"
helm template valid "$chart" -f "$chart/tests/server-dry-run-values.yaml" >/dev/null

# Match the reason as well as the exit code: another validation error (such as
# omitting the application image) must not make an invalid fixture pass.
reject() {
  local expected=$1 output
  shift
  if output=$(helm template invalid "$chart" "$@" 2>&1); then
    echo "Expected rejection: $expected" >&2
    exit 1
  fi
  grep -Fq "$expected" <<<"$output" || { printf '%s\n' "$output" >&2; exit 1; }
}
reject 'set web.image'
reject 'volumeMode' -f "$fixture" --set web.cachePersistentVolume.volumeMode=Block
reject 'existingClaim and volumeName' -f "$fixture" --set web.dataVolume.enabled=true,web.dataVolume.existingClaim=claim,web.dataVolume.volumeName=pv
reject 'needs ReadWriteMany' -f "$fixture" --set web.dataVolume.enabled=true,web.replicaCount=2
reject 'one of cpu, memory or requests' -f "$fixture" --set web.hpa.enabled=true
reject 'at least web.replicaCount' -f "$fixture" --set web.replicaCount=3,web.hpa.enabled=true,web.hpa.cpu=80,web.hpa.maxReplicas=2
reject 'exactly one' -f "$fixture" --set web.podDisruptionBudget.enabled=true,web.podDisruptionBudget.minAvailable=1,web.podDisruptionBudget.maxUnavailable=0
reject 'requires web.service.enabled' -f "$fixture" --set web.service.enabled=false,web.ingress.enabled=true
reject 'successThreshold=1' -f "$fixture" --set web.startupProbe.enabled=true,web.startupProbe.successThreshold=2
