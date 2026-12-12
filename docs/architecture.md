# Architecture

```mermaid
flowchart LR
  dev["Developer<br/>push / pull request"] --> ci["GitHub Actions: ci.yml<br/>ruff, pytest, hadolint, trivy,<br/>terraform validate, kubeconform"]
  ci --> kind[("Ephemeral kind cluster<br/>deploy + smoke test")]
  ci -->|"success on main"| cd["GitHub Actions: cd.yml"]
  cd -->|"OIDC AssumeRoleWithWebIdentity"| sts["AWS STS<br/>1h credentials"]
  cd -->|"docker push :git-sha"| ecr[("Amazon ECR<br/>immutable tags, scan on push")]
  cd -->|"ssm:SendCommand"| ssm["SSM Run Command"]

  subgraph vpc["VPC 10.42.0.0/16 — one public subnet, no NAT gateway"]
    node["EC2 t3.small · Amazon Linux 2023<br/>single-node k3s"]
    traefik["Traefik ingress :80"] --> svc["Service api"] --> pods["api pods x2<br/>non-root, read-only FS"]
  end

  ssm --> node
  node -->|"pull with instance role"| ecr
  user["Browser / smoke test"] -->|"HTTP :80"| traefik
  node -.->|"status checks, CPU, credits"| cw["CloudWatch alarms"]
  cw --> sns["SNS"] --> mail["Email"]
  budget["AWS Budget $5"] --> mail
  drift["drift.yml nightly<br/>terraform plan"] -->|"opens issue on drift"| issues["GitHub issue"]
```

## Request path

Browser → node public IP :80 → Traefik (k3s's built-in ingress controller) → `Service/api` (ClusterIP) → one of two `api` pods on :8000.

## Deploy path

1. A push to `main` runs `ci.yml`. The image is built, scanned and deployed to a throwaway kind cluster, then smoke tested.
2. When CI succeeds, `cd.yml` gets a 1-hour AWS session through GitHub OIDC (no stored keys) and pushes `delivery-lab-api:<git-sha>` to ECR.
3. `scripts/ssm_deploy.sh` renders the manifests and sends them, with `scripts/deploy.sh`, to the node through SSM Run Command.
4. On the node, `deploy.sh` refreshes the ECR pull secret, applies the manifests and waits for the rollout. If the rollout fails, it runs `kubectl rollout undo`.
5. CD runs `scripts/smoke_test.sh` against the public URL.

## Design decisions

| Decision | Why | Trade-off accepted for a lab |
|---|---|---|
| k3s on one EC2 node instead of EKS | EKS's control plane alone costs more per hour than the whole lab | No HA control plane; one node is a single point of failure |
| Public subnet, no NAT gateway | A NAT gateway costs more per hour than the t3.small | The node has a public IP; the security group is the boundary |
| SSM for shell and deploys | No SSH keys to manage, no open 22/6443, every command is logged in AWS | Slower than `kubectl` against an exposed API |
| GitHub OIDC with branch-scoped trust | No long-lived AWS keys in GitHub | Roles only work from `main` of this repo, by design |
| ECR immutable SHA tags | What CI tested is exactly what runs; easy rollback | Re-running a deploy must skip the push (handled in `cd.yml`) |
| S3 backend with `use_lockfile` | Remote, versioned, locked state without a DynamoDB table | Needs Terraform ≥ 1.10 |
| `ignore_changes = [ami]` | Stops a new AL2023 AMI from showing up as nightly "drift" | OS patching is done in place (Ansible/dnf) |
| IMDSv2 with hop limit 1 | Pods cannot reach the metadata service to borrow the node's IAM role | Tools inside pods cannot use the instance role either |
| Memory limit but no CPU limit | Avoids CPU throttling; the memory limit protects the 2 GiB node | A noisy pod can use idle CPU (acceptable) |
| Pod Security Admission `restricted` | The namespace rejects root or privileged pods | Every manifest must set a strict securityContext |
