# Troubleshooting log

Each entry: **symptom → how I diagnosed it → root cause → fix → how I prevent it.**

> The "Anticipated" section lists failures this stack is known to hit. As you build, move the ones you actually hit into "Incidents I hit", with the real error text, timestamps and what you tried first. Real entries are what interviewers ask about.

## Incidents I hit

### 2026-12-12: first CI run failed on `terraform fmt -check` (exit code 3)
- **Symptom:** the `Terraform fmt & validate` job failed in 6s with `Terraform exited with code 3`. The log listed 5 files: `bootstrap/main.tf`, `compute.tf`, `ecr.tf`, `iam_github_oidc.tf`, `monitoring.tf`. Lint, tests, image scan and the kind deploy all passed.
- **Diagnosis:** the 5 files were exactly the ones whose `=` alignment had been hand-edited before the first commit (Terraform wasn't installed locally). The assumption was that fmt aligns a line opening a multi-line value (`resources = [`) with the attributes above it. A first fix based on that guess failed CI again on one file. Running the real formatter locally (`terraform fmt -check -diff -recursive infra`, Terraform 1.10.5) showed the actual rule.
- **Root cause:** `terraform fmt` does **not** align lines that open a `[`, `{` or `(` spanning several lines, but it **does** align heredoc lines (`value = <<-EOT`). The hand edits had it backwards in both directions.
- **Fix:** ran `terraform fmt -recursive infra`, confirmed `terraform validate` passes for both stacks, and committed `.terraform.lock.hcl` (pins AWS provider 6.75.0). CI went green on run #15.
- **Prevention:**
  - Never hand-format HCL. Run `make fmt` before committing.
  - CI now runs `terraform fmt -check -diff`, so the log shows the exact lines to change instead of only the file names.
- **Time to resolve:** about 25 minutes, three pushes. The second push was a guess instead of reproducing locally, which is the real lesson: reproduce with the same tool and version CI uses before changing anything.

Add each new one with this template:

```
### YYYY-MM-DD — <short title>
- Symptom: <exact error message / what you saw>
- Diagnosis: <commands you ran and what they showed>
- Root cause:
- Fix:
- Prevention: <test, alert, pipeline check or doc you added>
- Time to resolve:
```

## Anticipated issues

### `exec format error` / pod CrashLoopBackOff right after the first deploy
- **Cause:** the image was built on an Apple Silicon Mac (arm64) and the node is amd64.
- **Diagnose:** `kubectl logs <pod> --previous` shows `exec format error`.
- **Fix:** build with `--platform linux/amd64` (`make build` / `make push` already do), or let CI build it.

### ImagePullBackOff: `no basic auth credentials` / `authorization token has expired`
- **Cause:** the `ecr-pull` secret is missing or older than 12 hours (ECR token lifetime), and a pod restarted on a node that does not have the image cached.
- **Diagnose:** `kubectl -n delivery-lab describe pod <pod>` → Events.
- **Fix:** re-run the deploy (`make deploy` or re-run `cd`), which refreshes the secret. A production setup would use the kubelet ECR credential provider.

### ImagePullBackOff: `not found`
- **Cause:** wrong tag, or the image was pushed to a different region/account.
- **Fix:** `aws ecr describe-images --repository-name delivery-lab-api` and compare with `kubectl get deploy api -o jsonpath='{..image}'`.

### GitHub Actions: `Not authorized to perform sts:AssumeRoleWithWebIdentity`
- **Causes, in order of likelihood:**
  1. The workflow is missing `permissions: id-token: write`.
  2. The `sub` claim does not match the trust policy: a different branch, a pull request, a GitHub `environment:` (changes `sub` to `repo:o/r:environment:name`), or `github_repo` with different capitalization.
  3. `AWS_ROLE_ARN` points to a role from a destroyed lab.
- **Fix:** compare the trust policy (`aws iam get-role --role-name aws-k8s-delivery-lab-gha-deploy`) with the token's claims. Keep CD on `main` with no environment.

### `EntityAlreadyExists: Provider with url https://token.actions.githubusercontent.com already exists`
- **Cause:** only one GitHub OIDC provider is allowed per AWS account.
- **Fix:** set `create_github_oidc_provider = false` in `terraform.tfvars`. Terraform then looks up the existing provider.

### ECR push: `tag invalid: The image tag ... already exists`
- **Cause:** tags are immutable and this SHA was already pushed (re-run of CD, or `make push` first).
- **Fix:** already handled: `cd.yml` checks `describe-images` and skips the push. That's deliberate idempotency.

### SSM: `InvalidInstanceId` / instance missing from Session Manager
- **Cause:** the SSM agent has not registered yet (takes 1–3 minutes after boot), the instance profile is missing `AmazonSSMManagedInstanceCore`, or there is no outbound internet.
- **Diagnose:** `aws ssm describe-instance-information --filters Key=InstanceIds,Values=<id>`.
- **Fix:** wait, then check the instance profile and egress rule.

### Deploy fails with `k3s: command not found` or `connection refused` to the API
- **Cause:** user data is still installing k3s.
- **Diagnose:** `make shell` → `sudo tail -n 100 /var/log/k3s-userdata.log`, then `sudo systemctl status k3s`.
- **Fix:** wait for `k3s bootstrap finished`. If it failed, read the log; usually a download timeout, fixed by re-applying.

### CrashLoopBackOff: `Read-only file system`
- **Cause:** `readOnlyRootFilesystem: true` and the process writes somewhere other than `/tmp`.
- **Fix:** mount an `emptyDir` at the path it needs (this repo mounts `/tmp`). Don't turn the read-only setting off.

### Pods rejected: `violates PodSecurity "restricted:latest"`
- **Cause:** a manifest change removed `runAsNonRoot`, `seccompProfile`, `allowPrivilegeEscalation: false` or `capabilities.drop: [ALL]`.
- **Fix:** restore the securityContext. The namespace is labelled to enforce this on purpose.

### Service returns 503 / port-forward fails: `no endpoints`
- **Diagnose:** `kubectl -n delivery-lab get endpoints api` is empty.
- **Cause:** Service selector labels don't match the pod labels, or the pods aren't Ready (failing readinessProbe).
- **Fix:** `kubectl get pods --show-labels`, compare with `spec.selector`; check `targetPort` matches the named container port `http`.

### `Error acquiring the state lock`
- **Cause:** another apply is running, or a previous run crashed and left the S3 lock file.
- **Fix:** confirm nothing is running (CI included), then `terraform -chdir=infra force-unlock <LOCK_ID>`. Never force-unlock while an apply is in progress.

### Nightly drift issue opened
- **Cause:** something changed outside Terraform (console edit, another script).
- **Fix:** read the plan in the issue. Keep the change by codifying it and running `make up`, or revert it by running `make up` as-is. Close the issue with a note saying which.

### Trivy fails CI on a CRITICAL CVE in `python:3.12-slim`
- **Cause:** a newly disclosed vulnerability in the base image with a fix available.
- **Fix:** rebuild to pick up the patched base. Dependabot's docker updates bump it. Only add a `.trivyignore` entry with a written justification and an expiry date.

### No alarm emails arrive
- **Cause:** the SNS email subscription was never confirmed.
- **Fix:** click the link in the "AWS Notification - Subscription Confirmation" email, then check `aws sns list-subscriptions-by-topic`.

## Alert runbooks

### api-target-down
Prometheus cannot scrape the API. Check `docker compose ps` (local) or `kubectl -n delivery-lab get pods` (cluster), then the pod logs. If pods are crash-looping, see the CrashLoopBackOff entries above.

### api-high-error-rate
More than 5% of user requests return 5xx. Check whether a deploy just happened (`kubectl rollout history deployment/api -n delivery-lab`). If yes, roll back first and investigate after: `kubectl -n delivery-lab rollout undo deployment/api`. Locally, check `CHAOS_ERROR_RATE` isn't still set.

### api-high-latency
p95 is above 500 ms. Check CPU credits (CloudWatch `CPUCreditBalance`), pod CPU (`kubectl top pods -n delivery-lab`) and `CHAOS_LATENCY_MS`.
