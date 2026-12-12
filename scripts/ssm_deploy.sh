#!/usr/bin/env bash
# Deploy an image to the k3s node through SSM Run Command: no SSH, no open k3s API port.
#
# Usage: AWS_REGION=us-east-1 scripts/ssm_deploy.sh <instance-id> <image>
# Needs locally: aws CLI, kubectl (only to render manifests with kustomize), jq.
# Used by .github/workflows/cd.yml and `make deploy`.
set -euo pipefail

INSTANCE_ID=${1:?usage: ssm_deploy.sh <instance-id> <image>}
IMAGE=${2:?usage: ssm_deploy.sh <instance-id> <image>}
REGION=${AWS_REGION:?AWS_REGION is required}
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
REGISTRY=${IMAGE%%/*}

for tool in aws kubectl jq base64; do
  command -v "$tool" >/dev/null || { echo "ERROR: $tool is required" >&2; exit 1; }
done

# Ship the deploy script and the rendered manifests as base64 strings inside the
# SSM command itself, so the node needs no git checkout and no extra credentials.
script_b64=$(base64 <"$ROOT/scripts/deploy.sh" | tr -d '\n')
manifests_b64=$(kubectl kustomize "$ROOT/k8s" | base64 | tr -d '\n')

params=$(jq -n \
  --arg script "$script_b64" \
  --arg manifests "$manifests_b64" \
  --arg image "$IMAGE" \
  --arg registry "$REGISTRY" \
  --arg region "$REGION" \
  '{commands: [
     "set -e",
     "echo \($script) | base64 -d > /tmp/lab-deploy.sh",
     "echo \($manifests) | base64 -d > /tmp/lab-manifests.yaml",
     "IMAGE=\($image) ECR_REGISTRY=\($registry) AWS_REGION=\($region) KUBECTL=\"k3s kubectl\" MANIFEST_FILE=/tmp/lab-manifests.yaml bash /tmp/lab-deploy.sh"
   ],
   executionTimeout: ["600"]}')

echo "==> Sending deploy of ${IMAGE} to ${INSTANCE_ID} via SSM"
command_id=$(aws ssm send-command \
  --region "$REGION" \
  --instance-ids "$INSTANCE_ID" \
  --document-name AWS-RunShellScript \
  --comment "deploy ${IMAGE##*:}" \
  --parameters "$params" \
  --query Command.CommandId --output text)
echo "    command id: $command_id"

status=Pending
for _ in $(seq 1 90); do
  sleep 5
  status=$(aws ssm get-command-invocation --region "$REGION" \
    --command-id "$command_id" --instance-id "$INSTANCE_ID" \
    --query Status --output text 2>/dev/null || echo Pending)
  case "$status" in
    Pending | InProgress | Delayed) echo "    status: $status" ;;
    *) break ;;
  esac
done

echo "==> Node output:"
aws ssm get-command-invocation --region "$REGION" \
  --command-id "$command_id" --instance-id "$INSTANCE_ID" \
  --query '[StandardOutputContent, StandardErrorContent]' --output text || true

if [[ "$status" != "Success" ]]; then
  echo "ERROR: deploy finished with status '$status'" >&2
  exit 1
fi
echo "==> Deploy succeeded"
