#!/usr/bin/env bash
# Tear down every lab resource, then prove nothing billable is left behind.
#
# Usage: scripts/destroy.sh                (asks you to type the project name)
#        CONFIRM=aws-k8s-delivery-lab scripts/destroy.sh   (non-interactive)
#
# Exit codes: 0 = clean, 1 = aborted/failed, 2 = destroyed but leftovers found.
set -euo pipefail

PROJECT="aws-k8s-delivery-lab"
ECR_REPO="delivery-lab-api"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TF=(terraform -chdir="$ROOT/infra")

for tool in terraform aws; do
  command -v "$tool" >/dev/null || { echo "ERROR: $tool is required" >&2; exit 1; }
done

REGION=${AWS_REGION:-$("${TF[@]}" output -raw aws_region 2>/dev/null || echo us-east-1)}
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)

echo "About to DESTROY all '${PROJECT}' resources"
echo "  AWS account: ${ACCOUNT}"
echo "  Region:      ${REGION}"
echo "(The Terraform state bucket from infra/bootstrap is kept. See 'make destroy-state'.)"

if [[ "${CONFIRM:-}" != "$PROJECT" ]]; then
  read -r -p "Type '${PROJECT}' to continue: " answer
  [[ "$answer" == "$PROJECT" ]] || { echo "Aborted."; exit 1; }
fi

echo "==> terraform destroy"
"${TF[@]}" destroy -input=false -auto-approve -var="aws_region=${REGION}"

echo "==> Verifying nothing billable is left"
leftovers=0

instances=$(aws ec2 describe-instances --region "$REGION" \
  --filters "Name=tag:Project,Values=${PROJECT}" \
            "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query 'Reservations[].Instances[].InstanceId' --output text)
if [[ -n "$instances" ]]; then
  echo "LEFTOVER EC2 instances tagged Project=${PROJECT}: ${instances}"
  echo "  Fix: aws ec2 terminate-instances --region ${REGION} --instance-ids ${instances}"
  leftovers=1
else
  echo "    EC2: no tagged instances left"
fi

if aws ecr describe-repositories --region "$REGION" --repository-names "$ECR_REPO" >/dev/null 2>&1; then
  echo "LEFTOVER ECR repository: ${ECR_REPO}"
  echo "  Fix: aws ecr delete-repository --region ${REGION} --repository-name ${ECR_REPO} --force"
  leftovers=1
else
  echo "    ECR: repository gone"
fi

volumes=$(aws ec2 describe-volumes --region "$REGION" \
  --filters "Name=tag:Project,Values=${PROJECT}" \
  --query 'Volumes[].VolumeId' --output text)
if [[ -n "$volumes" ]]; then
  echo "LEFTOVER EBS volumes: ${volumes}"
  leftovers=1
else
  echo "    EBS: no tagged volumes left"
fi

# Informational: the tagging API can list just-deleted resources for a few minutes.
tagged=$(aws resourcegroupstaggingapi get-resources --region "$REGION" \
  --tag-filters "Key=Project,Values=${PROJECT}" \
  --query 'ResourceTagMappingList[].ResourceARN' --output text 2>/dev/null || true)
if [[ -n "$tagged" ]]; then
  echo "NOTE: tagging API still lists these ARNs (often stale for a few minutes after delete):"
  tr '\t' '\n' <<<"$tagged" | sed 's/^/    /'
fi

# Stop the scheduled drift check and CD from running against a deleted lab.
if command -v gh >/dev/null && gh repo view >/dev/null 2>&1; then
  gh variable set LAB_ACTIVE --body false && echo "    GitHub: LAB_ACTIVE=false"
fi

if ((leftovers)); then
  echo "!!! Destroy finished but leftovers were found. Clean them up to avoid charges."
  exit 2
fi
echo "==> Clean. Nothing billable from this lab remains in ${REGION} (except the cents-per-month state bucket)."
