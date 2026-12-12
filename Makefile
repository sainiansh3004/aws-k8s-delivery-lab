SHELL := /bin/bash
.DEFAULT_GOAL := help

PROJECT    := aws-k8s-delivery-lab
IMAGE_NAME := delivery-lab-api
GIT_SHA    := $(shell git rev-parse HEAD 2>/dev/null || echo dev)
SHORT_SHA  := $(shell git rev-parse --short HEAD 2>/dev/null || echo dev)
TF         := terraform -chdir=infra
TFB        := terraform -chdir=infra/bootstrap
VENV       := .venv
COMPOSE    := docker compose -f monitoring/docker-compose.yml

# Region: Terraform output once the lab exists, otherwise $AWS_REGION, otherwise us-east-1.
AWS_REGION ?= us-east-1
REGION      = $(shell $(TF) output -raw aws_region 2>/dev/null || echo $(AWS_REGION))
ECR_URL     = $(shell $(TF) output -raw ecr_repository_url 2>/dev/null)

.PHONY: help install lint test run build compose-up compose-down load chaos \
        bootstrap init fmt validate plan up harden gh-vars push deploy smoke shell \
        destroy destroy-state

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

# ---------------------------------------------------------------- local app
$(VENV)/.installed: app/requirements.txt app/requirements-dev.txt
	python3 -m venv $(VENV)
	$(VENV)/bin/pip install -q --upgrade pip
	$(VENV)/bin/pip install -q -r app/requirements-dev.txt
	touch $@

install: $(VENV)/.installed ## Create .venv with app + dev dependencies

lint: install ## Ruff lint
	$(VENV)/bin/ruff check app

test: install ## Unit tests
	cd app && ../$(VENV)/bin/pytest -q

run: install ## Run the API locally on :8000 with autoreload
	cd app && ../$(VENV)/bin/uvicorn main:app --reload --port 8000

build: ## Build the image for linux/amd64 (matches the EC2 node, even on Apple Silicon)
	docker build --platform linux/amd64 --build-arg APP_VERSION=$(SHORT_SHA) -t $(IMAGE_NAME):local app

compose-up: ## Start API + Prometheus + Grafana locally (:8000, :9090, :3000)
	$(COMPOSE) up -d --build

compose-down: ## Stop the local stack and delete its data
	$(COMPOSE) down -v

load: ## Send ~4 minutes of traffic to the local API
	@echo "Sending traffic to http://localhost:8000/ (Ctrl-C to stop)"
	@for i in $$(seq 1 1200); do curl -s -o /dev/null http://localhost:8000/; sleep 0.2; done

chaos: ## Restart the local API with 30% errors + send load: ApiHighErrorRate fires (see :9090/alerts)
	CHAOS_ERROR_RATE=0.3 $(COMPOSE) up -d api
	$(MAKE) load
	$(COMPOSE) up -d api

# ---------------------------------------------------------------- infrastructure
bootstrap: ## One-time: create the S3 state bucket and write infra/backend.hcl
	$(TFB) init -input=false
	$(TFB) apply -var="aws_region=$(AWS_REGION)"
	$(TFB) output -raw backend_hcl > infra/backend.hcl
	@echo "Wrote infra/backend.hcl"

init: ## terraform init against the S3 backend
	@test -f infra/backend.hcl || { echo "Run 'make bootstrap' first"; exit 1; }
	$(TF) init -input=false -backend-config=backend.hcl

fmt: ## terraform fmt (rewrites files)
	terraform fmt -recursive infra

validate: ## terraform validate without touching the backend
	$(TF) init -backend=false -input=false >/dev/null
	$(TF) validate

plan: init ## Show what `make up` would change
	$(TF) plan

up: init ## Create/update the lab (read the plan, then type yes)
	$(TF) apply
	@echo "Next: confirm the SNS email, then 'make gh-vars'"

harden: ## Run the Ansible hardening playbook (requires ssh_public_key in terraform.tfvars)
	ansible-galaxy collection install -r ansible/requirements.yml >/dev/null
	LAB_HOST=$$($(TF) output -raw public_ip) ansible-playbook -i ansible/inventory.ini ansible/harden.yml

gh-vars: ## Copy Terraform outputs into GitHub repo variables (gh CLI) and enable CD/drift
	gh variable set AWS_REGION --body "$(REGION)"
	gh variable set AWS_ROLE_ARN --body "$$($(TF) output -raw ci_role_arn)"
	gh variable set AWS_DRIFT_ROLE_ARN --body "$$($(TF) output -raw drift_role_arn)"
	gh variable set ECR_REPOSITORY_URL --body "$(ECR_URL)"
	gh variable set INSTANCE_ID --body "$$($(TF) output -raw instance_id)"
	gh variable set APP_URL --body "$$($(TF) output -raw app_url)"
	gh variable set TF_STATE_BUCKET --body "$$($(TFB) output -raw state_bucket)"
	gh variable set LAB_ACTIVE --body true
	@echo "Also set once: gh secret set MY_IP, gh secret set ALERT_EMAIL (used by drift.yml)"

push: ## Build linux/amd64 and push to ECR tagged with the full git SHA
	aws ecr get-login-password --region $(REGION) | docker login --username AWS --password-stdin $(firstword $(subst /, ,$(ECR_URL)))
	docker build --platform linux/amd64 --build-arg APP_VERSION=$(SHORT_SHA) -t $(ECR_URL):$(GIT_SHA) app
	docker push $(ECR_URL):$(GIT_SHA)

deploy: ## Deploy the current git SHA to the k3s node via SSM (after `make push`)
	AWS_REGION=$(REGION) scripts/ssm_deploy.sh "$$($(TF) output -raw instance_id)" "$(ECR_URL):$(GIT_SHA)"

smoke: ## Smoke test the public URL
	scripts/smoke_test.sh "$$($(TF) output -raw app_url)"

shell: ## Open a shell on the node through SSM (no SSH, no open port)
	aws ssm start-session --region $(REGION) --target "$$($(TF) output -raw instance_id)"

destroy: ## Destroy the lab and verify nothing billable is left
	AWS_REGION=$(REGION) scripts/destroy.sh

destroy-state: ## Retire the lab for good: delete the state bucket too (run after `make destroy`)
	$(TFB) apply -var="aws_region=$(AWS_REGION)" -var="force_destroy=true"
	$(TFB) destroy -var="aws_region=$(AWS_REGION)" -var="force_destroy=true"
	rm -f infra/backend.hcl
