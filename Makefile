# -----------------------------------------------------------------------------
# Make targets. Offline targets (setup, test, lint, check, data, run) need only
# Python. Terraform targets need the Terraform CLI (or Docker: make docker-*).
# -----------------------------------------------------------------------------
SHELL      := /bin/bash
PYTHON     ?= python3
ENV        ?= dev
TF_DIR     := terraform/environments/$(ENV)
MODULES    := $(wildcard terraform/modules/*)
TESTED     := $(patsubst %/tests,%,$(wildcard terraform/modules/*/tests))
PLAN_FILE  := tfplan

.PHONY: help setup test lint fmt check data run clean \
        tf-fmt tf-fmt-check tf-validate tf-test tflint checkov \
        init plan show-plan policy policy-test apply destroy bootstrap \
        docker-fmt docker-validate docker-checkov docker-conftest-verify

help: ## Show targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  %-22s %s\n",$$1,$$2}'

# ----------------------------- Python / offline ------------------------------
setup: ## Install Python tooling (tfguard, pytest, ruff)
	$(PYTHON) -m pip install -r requirements-dev.txt

test: ## Run the offline test-suite (HCL parsing, conventions, policies)
	$(PYTHON) -m pytest -q

lint: ## Ruff lint + format check
	$(PYTHON) -m ruff check src tests scripts glue dags
	$(PYTHON) -m ruff format --check src tests scripts glue dags

fmt: ## Format Python code
	$(PYTHON) -m ruff format src tests scripts glue dags

check: ## Static convention + layout checks on all Terraform code (no CLI needed)
	PYTHONPATH=src $(PYTHON) -m tfguard check terraform
	PYTHONPATH=src $(PYTHON) -m tfguard fmt terraform

data: ## Generate sample plan JSON files for the policy engine
	PYTHONPATH=src $(PYTHON) scripts/generate_sample_plans.py --out build/sample-plans

run: data check ## Inventory + policy evaluation on the generated sample plans
	PYTHONPATH=src $(PYTHON) -m tfguard inventory terraform
	-PYTHONPATH=src $(PYTHON) -m tfguard plan-policy build/sample-plans/plan_compliant.json
	-PYTHONPATH=src $(PYTHON) -m tfguard plan-policy build/sample-plans/plan_noncompliant.json

# ----------------------------- Terraform (CLI required) ----------------------
tf-fmt: ## terraform fmt (rewrite)
	terraform fmt -recursive terraform

tf-fmt-check: ## terraform fmt -check (CI)
	terraform fmt -check -recursive -diff terraform

tf-validate: ## init -backend=false + validate every module and environment
	@set -e; for d in $(MODULES) terraform/environments/dev terraform/environments/prod terraform/bootstrap; do \
	  echo ">> $$d"; terraform -chdir=$$d init -backend=false -input=false >/dev/null; \
	  terraform -chdir=$$d validate; done

tf-test: ## terraform test for every module that has tests/ (mock providers, no AWS)
	@set -e; for d in $(TESTED); do echo ">> $$d"; \
	  terraform -chdir=$$d init -backend=false -input=false >/dev/null; terraform -chdir=$$d test; done

tflint: ## TFLint with the AWS ruleset
	tflint --init --config=$(CURDIR)/.tflint.hcl
	tflint --recursive --config=$(CURDIR)/.tflint.hcl

checkov: ## Checkov static security scan
	checkov --config-file .checkov.yaml

init: ## terraform init with remote backend (ENV=dev|prod)
	terraform -chdir=$(TF_DIR) init -backend-config=backend.hcl -input=false

plan: init ## terraform plan to a file (ENV=dev|prod)
	terraform -chdir=$(TF_DIR) plan -var-file=$(ENV).tfvars -lock-timeout=5m -out=$(PLAN_FILE)

show-plan: ## Render the saved plan as JSON for policy checks
	terraform -chdir=$(TF_DIR) show -json $(PLAN_FILE) > $(TF_DIR)/plan.json

policy: show-plan ## Conftest + tfguard on the real plan
	conftest test $(TF_DIR)/plan.json --policy policy/opa
	PYTHONPATH=src $(PYTHON) -m tfguard plan-policy $(TF_DIR)/plan.json

policy-test: ## Unit tests of the Rego policies
	conftest verify --policy policy/opa

apply: ## Apply the SAVED plan (exactly what was reviewed)
	terraform -chdir=$(TF_DIR) apply -input=false $(PLAN_FILE)

destroy: ## Destroy an environment (asks for confirmation; never use in prod)
	@if [ "$(ENV)" = "prod" ]; then echo "Refusing to destroy prod from make."; exit 1; fi
	terraform -chdir=$(TF_DIR) destroy -var-file=$(ENV).tfvars

bootstrap: ## Create state bucket, lock table and CI roles in the current account
	terraform -chdir=terraform/bootstrap init
	terraform -chdir=terraform/bootstrap workspace select -or-create $(ENV)
	terraform -chdir=terraform/bootstrap apply -var-file=$(ENV).tfvars

# ----------------------------- Docker toolbox (no local installs) -------------
docker-fmt: ## terraform fmt -check inside a container
	docker compose run --rm terraform fmt -check -recursive terraform

docker-validate: ## validate the dev root module inside a container
	docker compose run --rm terraform -chdir=terraform/environments/dev init -backend=false
	docker compose run --rm terraform -chdir=terraform/environments/dev validate

docker-checkov: ## Checkov inside a container
	docker compose run --rm checkov

docker-conftest-verify: ## Rego unit tests inside a container
	docker compose run --rm conftest verify --policy policy/opa

clean: ## Remove generated files and caches
	rm -rf build .pytest_cache .ruff_cache
	find . -type d -name __pycache__ -prune -exec rm -rf {} +
	find terraform -type d -name .terraform -prune -exec rm -rf {} +
	find terraform -name 'tfplan' -o -name 'plan.json' | xargs rm -f
