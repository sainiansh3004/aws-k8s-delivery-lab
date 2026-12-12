#!/usr/bin/env bash
# Deploy the API to the current Kubernetes cluster and roll back automatically if the rollout fails.
#
# Runs in two places:
#   CI (kind):      IMAGE=delivery-lab-api:ci scripts/deploy.sh
#   EC2 node (k3s): sent by scripts/ssm_deploy.sh with KUBECTL="k3s kubectl",
#                   MANIFEST_FILE=<pre-rendered manifests> and ECR_REGISTRY set.
#
# Environment:
#   IMAGE             (required) full image reference to deploy
#   KUBECTL           kubectl command, default "kubectl"
#   MANIFEST_FILE     pre-rendered manifests; default renders ./k8s with kustomize
#   ECR_REGISTRY      if set, (re)creates the ecr-pull secret from the node's IAM role
#   AWS_REGION        required when ECR_REGISTRY is set
#   NAMESPACE         default "delivery-lab"
#   ROLLOUT_TIMEOUT   default "180s"
set -euo pipefail

: "${IMAGE:?IMAGE is required, e.g. IMAGE=delivery-lab-api:ci}"
read -r -a KCTL <<<"${KUBECTL:-kubectl}"
NAMESPACE=${NAMESPACE:-delivery-lab}
ROLLOUT_TIMEOUT=${ROLLOUT_TIMEOUT:-180s}
PLACEHOLDER_IMAGE="delivery-lab-api:local"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

k() { "${KCTL[@]}" "$@"; }

if [[ -n "${MANIFEST_FILE:-}" ]]; then
  rendered=$(cat "$MANIFEST_FILE")
else
  rendered=$(k kustomize "$ROOT/k8s")
fi

if ! grep -q "image: ${PLACEHOLDER_IMAGE}" <<<"$rendered"; then
  echo "ERROR: placeholder image '${PLACEHOLDER_IMAGE}' not found in manifests" >&2
  exit 1
fi

echo "==> Deploying ${IMAGE} to namespace ${NAMESPACE}"

# Namespace first, so the pull secret exists before any pod tries to start.
k create namespace "$NAMESPACE" --dry-run=client -o yaml | k apply -f -

if [[ -n "${ECR_REGISTRY:-}" ]]; then
  echo "==> Refreshing ECR pull secret (ECR tokens expire after 12 hours)"
  ecr_password=$(aws ecr get-login-password --region "${AWS_REGION:?AWS_REGION is required with ECR_REGISTRY}")
  k -n "$NAMESPACE" create secret docker-registry ecr-pull \
    --docker-server="$ECR_REGISTRY" \
    --docker-username=AWS \
    --docker-password="$ecr_password" \
    --dry-run=client -o yaml | k apply -f -
  unset ecr_password
fi

sed "s|image: ${PLACEHOLDER_IMAGE}|image: ${IMAGE}|" <<<"$rendered" | k apply -f -

echo "==> Waiting for rollout (timeout ${ROLLOUT_TIMEOUT})"
if ! k -n "$NAMESPACE" rollout status deployment/api --timeout="$ROLLOUT_TIMEOUT"; then
  echo "!!! Rollout failed. Diagnostics:" >&2
  k -n "$NAMESPACE" get pods -o wide || true
  k -n "$NAMESPACE" describe deployment api | tail -n 25 || true
  k -n "$NAMESPACE" get events --sort-by=.lastTimestamp | tail -n 20 || true
  k -n "$NAMESPACE" logs -l app.kubernetes.io/name=api --tail=50 --all-containers || true
  echo "!!! Rolling back to the previous ReplicaSet" >&2
  k -n "$NAMESPACE" rollout undo deployment/api || echo "(no previous revision to roll back to)" >&2
  exit 1
fi

k -n "$NAMESPACE" get deploy,pods,svc,ingress -o wide
echo "==> Deployed ${IMAGE}"
