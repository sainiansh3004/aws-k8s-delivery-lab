# aws-k8s-delivery-lab

[![ci](../../actions/workflows/ci.yml/badge.svg)](../../actions/workflows/ci.yml)
[![cd](../../actions/workflows/cd.yml/badge.svg)](../../actions/workflows/cd.yml)

A small, complete delivery platform on AWS. **Terraform** builds the infrastructure, **GitHub Actions** (plus a **Jenkinsfile**) tests, scans and ships a **Docker** image, **Kubernetes** (k3s) runs it, **Prometheus/Grafana and CloudWatch** watch it, and one script tears it all down. CI authenticates to AWS through **GitHub OIDC**, so no AWS access keys are stored anywhere.

Total running cost is about **$1–2 per weekend** (see [Cost & cleanup](#cost--cleanup)).

---

## What this demonstrates

| Skill | Where it is in this repo |
|---|---|
| CI/CD pipelines (GitHub Actions, Jenkins) | [`ci.yml`](.github/workflows/ci.yml), [`cd.yml`](.github/workflows/cd.yml), [`Jenkinsfile`](Jenkinsfile) |
| Infrastructure as Code (Terraform, Ansible) on AWS | [`infra/`](infra), [`ansible/harden.yml`](ansible/harden.yml) |
| Docker: multi-stage, non-root, scanned | [`app/Dockerfile`](app/Dockerfile), Trivy + hadolint in CI |
| Kubernetes: probes, rolling updates, rollback, HPA, Ingress | [`k8s/`](k8s), [`scripts/deploy.sh`](scripts/deploy.sh) |
| Monitoring, logging, alerting | [`monitoring/`](monitoring), [`infra/monitoring.tf`](infra/monitoring.tf) |
| Least-privilege IAM, secret handling | [`infra/iam_github_oidc.tf`](infra/iam_github_oidc.tf), [`infra/compute.tf`](infra/compute.tf) |
| Cost hygiene | $5 AWS Budget, no NAT gateway, `standard` CPU credits, [`scripts/destroy.sh`](scripts/destroy.sh) |
| Drift detection | [`drift.yml`](.github/workflows/drift.yml): nightly `terraform plan` opens an issue |
| Linux, Bash, Python scripting | [`scripts/`](scripts), [`infra/templates/k3s-userdata.sh`](infra/templates/k3s-userdata.sh), [`app/`](app) |
| Debugging and documentation | [`docs/TROUBLESHOOTING.md`](docs/TROUBLESHOOTING.md), [`docs/architecture.md`](docs/architecture.md) |

## Architecture

```mermaid
flowchart LR
  push["git push main"] --> ci["ci.yml<br/>test, scan, kind deploy"]
  ci --> cd["cd.yml"]
  cd -->|OIDC| aws["AWS STS"]
  cd -->|push :sha| ecr[("ECR")]
  cd -->|SSM Run Command| node["EC2 t3.small<br/>k3s"]
  node -->|pull| ecr
  user["Browser"] -->|":80"| node
  node -.-> cw["CloudWatch alarms → SNS email"]
```

Full diagram, request and deploy paths, and design trade-offs: [docs/architecture.md](docs/architecture.md).

## Repository layout

```
app/                 FastAPI service (/healthz, /readyz, /metrics), tests, Dockerfile
infra/               Terraform: VPC, EC2 + k3s, ECR, IAM/OIDC, CloudWatch, Budget
infra/bootstrap/     One-time S3 state bucket (versioned, encrypted, TLS-only)
ansible/             Host hardening + node_exporter
k8s/                 Namespace (PSA restricted), Deployment, Service, Ingress, HPA, Kustomization
monitoring/          Local Prometheus + Grafana + alert rules (docker compose)
scripts/             deploy, SSM deploy, smoke tests, destroy
ci/jenkins/          Local Jenkins image for running the Jenkinsfile
.github/workflows/   ci, cd, drift
docs/                Architecture and troubleshooting log
```

## Prerequisites

`git`, `make`, Python 3.9+, Docker, Terraform ≥ 1.10, AWS CLI v2 (logged in to an account you own), `kubectl`, `jq`, `gh` (GitHub CLI). Optional: Ansible, plus the AWS Session Manager plugin for `make shell`.

## Quickstart: local (free, ~10 minutes)

```bash
make test          # creates .venv, runs the unit tests (make lint for ruff)
make compose-up    # API :8000, Prometheus :9090, Grafana :3000 (dashboard "Delivery Lab API (RED)")
make chaos         # 30% injected errors + traffic → ApiHighErrorRate goes PENDING → FIRING at :9090/alerts
make compose-down
```

## Quickstart: AWS

```bash
# 1. Remote state bucket (once per account)
export AWS_REGION=us-east-1
make bootstrap

# 2. Your settings
cp infra/terraform.tfvars.example infra/terraform.tfvars
#    edit: my_ip (curl -s https://checkip.amazonaws.com → add /32), alert_email, github_repo

# 3. Build the lab (read the plan before typing yes)
make up
#    → confirm the "AWS Notification - Subscription Confirmation" email, or alarms stay silent

# 4. Wire GitHub to AWS (repo variables; no secrets except these two)
make gh-vars
gh secret set MY_IP --body "203.0.113.45/32"      # your real /32
gh secret set ALERT_EMAIL --body "you@example.com" # your real email

# 5. Ship it
git push origin main      # ci.yml → cd.yml → live at the app_url output
make smoke

# 6. Optional: harden the host with Ansible (set ssh_public_key in tfvars first, then make up)
make harden

# 7. Tear down, and verify nothing is left
make destroy
```

Handy: `make shell` opens an SSM session on the node (no SSH). `make help` lists every target.

## CI/CD pipeline

**`ci.yml`** runs on every PR and every push to `main`:

| Job | Steps | Fails when |
|---|---|---|
| Lint & unit tests | ruff, pytest | style error, failing test |
| Terraform | `fmt -check`, `validate` (main + bootstrap) | unformatted or invalid HCL |
| Image & kind deploy | hadolint → build → Trivy → kubeconform → kind cluster → `deploy.sh` → smoke test | Dockerfile issues, fixable CRITICAL CVE, invalid manifest, failed rollout, unhealthy app |

**`cd.yml`** runs only after `ci` succeeds on a push to `main`:
1. Assumes `aws-k8s-delivery-lab-gha-deploy` through OIDC (trust limited to `repo:<owner>/<repo>:ref:refs/heads/main`).
2. Pushes `delivery-lab-api:<full-git-sha>` to ECR. It skips the push if the SHA already exists, because tags are immutable.
3. `scripts/ssm_deploy.sh` sends the rendered manifests and `deploy.sh` to the node through SSM.
4. `deploy.sh` refreshes the ECR pull secret, applies, waits for the rollout, and **rolls back automatically** if it fails.
5. Smoke tests the public URL.

**`drift.yml`** runs nightly. It does a read-only `terraform plan -lock=false -detailed-exitcode` with a separate read-only role. Exit code 2 opens or updates a `drift` issue.

**`Jenkinsfile`** runs the same CI stages for Jenkins shops. Deploys stay in GitHub Actions because OIDC gives short-lived credentials, while Jenkins would need stored keys.

### Run the Jenkinsfile locally

```bash
docker build -t lab-jenkins ci/jenkins
mkdir -p "$HOME/jenkins_home"
# Same path inside and outside the container, so `docker run -v $WORKSPACE/...` mounts resolve on the host.
# Runs as root only to reach the Docker socket. Local throwaway use only.
docker run -d --name lab-jenkins -u root -p 127.0.0.1:8081:8080 \
  -e JENKINS_HOME="$HOME/jenkins_home" -v "$HOME/jenkins_home:$HOME/jenkins_home" \
  -v /var/run/docker.sock:/var/run/docker.sock lab-jenkins
cat "$HOME/jenkins_home/secrets/initialAdminPassword"
```

Open http://127.0.0.1:8081, install suggested plugins, then create a **Pipeline** job using "Pipeline script from SCM" pointed at this repo. Screenshot the stage view, then remove it all with `docker rm -f lab-jenkins`.

## Infrastructure

| Resource | Notes |
|---|---|
| VPC `10.42.0.0/16`, one public subnet, IGW | **No NAT gateway** (it would cost more than the instance). The default SG is taken over and left empty |
| Security group | 80 from the internet (or only `my_ip` if `allow_public_http = false`); 22 **only** from `my_ip` and only when an SSH key is set; 6443 never exposed |
| EC2 `t3.small`, Amazon Linux 2023 | k3s via user data, IMDSv2 with hop limit 1, encrypted gp3, `standard` CPU credits, SSM instance profile |
| ECR `delivery-lab-api` | Immutable tags, scan on push, keeps the last 10 images, `force_delete` for clean teardown |
| IAM | Node: SSM + pull from this one repo. CI deploy role: push to this one repo + `SendCommand` to this one instance. Drift role: read-only |
| CloudWatch → SNS email | System status (auto-recover), instance status, CPU > 80%, CPU credits low |
| AWS Budget | $5/month: email at 80% actual and 100% forecasted |
| State | S3 backend: versioned, encrypted, TLS-only, native lock file (`use_lockfile`) |

All resources carry `Project = aws-k8s-delivery-lab`, `Owner = ansh-saini`, `TTL = weekend-lab` through provider `default_tags`.

## Security

- **No static AWS keys.** GitHub OIDC tokens are exchanged for 1-hour role sessions, and the trust policy pins the repo and branch.
- **Least privilege.** Each role can touch only its own ECR repo or instance. `ecr:GetAuthorizationToken` and the SSM read calls use `*` only because AWS does not support resource scoping for them.
- **No inbound admin ports.** Shell access and deploys go through SSM. SSH is optional and `/32`-restricted.
- **Container.** Multi-stage build, non-root UID 10001, read-only root filesystem, all capabilities dropped, seccomp `RuntimeDefault`, enforced by Pod Security Admission `restricted`.
- **Supply chain.** hadolint, Trivy (fails on fixable CRITICAL CVEs), pinned tool versions, Dependabot for Actions, pip, Docker and Terraform.
- **Secrets.** The repo contains none. `terraform.tfvars` and `backend.hcl` are gitignored. The ECR pull secret is created on the node from the instance role and refreshed on every deploy.

## Observability

| Signal | Where | Alert |
|---|---|---|
| Request rate / errors / latency (RED) | `/metrics` → Prometheus → Grafana | `ApiHighErrorRate` (> 5% for 2m), `ApiHighLatencyP95` (> 500ms for 5m) |
| App availability | Prometheus `up` | `ApiTargetDown` (1m) |
| Host health | CloudWatch status checks | auto-recover + email |
| Capacity | CloudWatch CPU, CPU credits | email |
| Spend | AWS Budgets | email |
| Host metrics | node_exporter :9100 (installed by Ansible) | — |

Alerts are symptom-based, every alert links to a runbook in [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md#alert-runbooks), and health/metrics endpoints are excluded from the error ratio.

**Proof screenshots** (add yours to `docs/screenshots/`): green CI run, Grafana dashboard, an alert FIRING during `make chaos`, the budget, the CloudWatch alarm list, and the empty console after `make destroy`.

## Cost & cleanup

Estimated weekend cost (48 hours, us-east-1 on-demand; check the AWS pricing pages for your region):

| Item | Approx. |
|---|---|
| EC2 t3.small (~$0.0208/h) | ~$1.00 |
| Public IPv4 address (~$0.005/h) | ~$0.24 |
| EBS gp3 20 GB | ~$0.11 |
| ECR storage, S3 state, alarms, SNS email | cents or free tier |
| **Total** | **≈ $1.50** |

```bash
make destroy        # asks you to type the project name, runs terraform destroy, then checks for
                    # leftover tagged EC2 instances, EBS volumes and the ECR repo; sets LAB_ACTIVE=false
make destroy-state  # only when retiring the lab: also deletes the state bucket
```

## Weekend build schedule

| Block | Goal | Done when |
|---|---|---|
| **Sat AM (3h)** | App, tests, Dockerfile, local monitoring | `make test` passes; `make chaos` makes `ApiHighErrorRate` fire; screenshot taken |
| **Sat PM (4h)** | `make bootstrap`, `make up`, k3s healthy, first manual `make push && make deploy` | App reachable on `app_url`; SNS email confirmed |
| **Sun AM (4h)** | Push to GitHub, `make gh-vars`, CI green, CD deploys on push, (optional) Jenkins run | A one-line code change reaches the live URL with no manual steps |
| **Sun PM (3h)** | Break something on purpose and fix it, write README results, screenshots, `make destroy` | `destroy.sh` prints "Clean"; 2+ real entries in TROUBLESHOOTING.md; repo pinned on your profile |

**If you fall behind, cut in this order:** `drift.yml` → Ansible → Jenkins run → CD to EC2 (keep the kind deploy in CI). Never cut the troubleshooting log or the destroy.

**Things to break on purpose (and log):** push an arm64 image; set a wrong Service selector; delete the `ecr-pull` secret and restart a pod; change the SG in the console and run `drift`; set the memory limit to `16Mi`.

## Production gaps (what I would change for real traffic)

- **Cluster:** EKS (or k3s HA with 3 servers) across 2–3 AZs behind an ALB, instead of one node with a public IP.
- **Network:** private subnets for nodes, VPC endpoints for ECR, S3 and SSM (cheaper than a NAT gateway), and VPC flow logs.
- **TLS and edge:** cert-manager + Let's Encrypt or ACM on an ALB; block `/metrics` at the ingress; add a WAF.
- **Delivery:** Helm chart + Argo CD (GitOps) instead of push-based SSM deploys; canary or blue/green with automated analysis; a separate staging environment.
- **Registry auth:** the kubelet ECR credential provider instead of a refreshed pull secret.
- **Observability:** kube-prometheus-stack in-cluster, Alertmanager routing (page vs ticket), centralized logs (Loki or CloudWatch Logs via Fluent Bit), tracing (OpenTelemetry), SLOs with error budgets.
- **Security:** Actions pinned to commit SHAs, signed images (cosign) with admission verification, NetworkPolicies, Secrets Manager + External Secrets, a drift role narrowed from `ReadOnlyAccess`, GuardDuty, and CloudTrail alerts.
- **IaC:** Terraform modules with separate state per environment, tflint/checkov in CI, plan output posted on PRs, and applies only from CI.
- **Resilience:** PodDisruptionBudget, backups (Velero), autoscaling nodes (Karpenter), and load tests before launch.

## AWS → Azure mapping (AZ-104)

| This lab (AWS) | Azure equivalent | AZ-104 area |
|---|---|---|
| VPC, subnet, security group | Virtual Network, subnet, Network Security Group | Virtual networking |
| Internet Gateway / public IP | Public IP address on the NIC / VNet default outbound | Virtual networking |
| EC2 t3.small + user data | Virtual Machine (B2s) + cloud-init / Custom Script Extension | Compute |
| k3s on EC2 / EKS | k3s on a VM / Azure Kubernetes Service (AKS) | Compute |
| ECR | Azure Container Registry (ACR) | Compute (containers) |
| IAM roles, instance profile | Microsoft Entra ID, Azure RBAC, Managed Identity | Identities & governance |
| GitHub OIDC → IAM role | GitHub OIDC → Entra workload identity federation (federated credential) | Identities & governance |
| SSM Session Manager / Run Command | Azure Bastion / VM Run Command | Compute |
| CloudWatch metrics & alarms, SNS | Azure Monitor metrics, alert rules, action groups | Monitoring |
| AWS Budgets | Cost Management budgets | Identities & governance |
| `default_tags` | Resource tags + Azure Policy (require tags) | Identities & governance |
| S3 state bucket + lock file | Storage Account blob container (Terraform `azurerm` backend, blob lease lock) | Storage |
| Terraform `aws` provider | Terraform `azurerm` provider (or Bicep) | — |

A next step would be an `infra-azure/` port of this stack. Until then, this table is the honest scope: the lab is AWS-only.

## Troubleshooting

See [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md): real incidents first, then known failure modes (arm64 images, ECR token expiry, OIDC `sub` mismatches, SSM registration, PSA rejections, state locks, drift) and alert runbooks.
