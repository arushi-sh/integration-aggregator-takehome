SHELL := /bin/bash

APP_NAMESPACE ?= integration-aggregator
RELEASE ?= integration-aggregator
IMAGE ?= integration-aggregator
IMAGE_TAG ?= $(shell (find cmd internal -type f -name '*.go' -print | LC_ALL=C sort | xargs shasum -a 256; shasum -a 256 Dockerfile go.mod go.sum) | shasum -a 256 | cut -c1-12)
CHART_DIR := deploy/helm/integration-aggregator
TOKEN_SECRET := integration-aggregator-openbao
INTEGRATION_PORT ?= 18080
MOCK_OAUTH_PORT ?= 18081
PERF_PORT ?= 18082
PERF_DURATION ?= 20s
PERF_LEVELS ?= 1 5 10
PERF_REPORT ?= perf/REPORT.md

.PHONY: build up down test integration-test perf-test

build:
	docker build -t $(IMAGE):$(IMAGE_TAG) .

up:
	@if ! minikube status >/dev/null 2>&1; then minikube start; fi
	@test -n "$${OPENBAO_TOKEN:-}" || { echo "OPENBAO_TOKEN must be set in the environment" >&2; exit 1; }
	docker build -t $(IMAGE):$(IMAGE_TAG) .
	minikube image load $(IMAGE):$(IMAGE_TAG)
	set -o pipefail; kubectl create namespace $(APP_NAMESPACE) --dry-run=client -o yaml | kubectl apply -f -
	set -o pipefail; kubectl create secret generic $(TOKEN_SECRET) --namespace $(APP_NAMESPACE) --from-literal=OPENBAO_TOKEN="$${OPENBAO_TOKEN}" --dry-run=client -o yaml | kubectl apply -f -
	helm upgrade --install $(RELEASE) $(CHART_DIR) --namespace $(APP_NAMESPACE) --set-string image.repository=$(IMAGE) --set-string image.tag=$(IMAGE_TAG) --wait --timeout 180s
	kubectl rollout status deployment/$(RELEASE) --namespace $(APP_NAMESPACE) --timeout=180s

down:
	helm uninstall $(RELEASE) --namespace $(APP_NAMESPACE) --ignore-not-found
	kubectl delete secret $(TOKEN_SECRET) --namespace $(APP_NAMESPACE) --ignore-not-found
	kubectl delete -f deploy/test/mock-oauth2-server.yaml --namespace $(APP_NAMESPACE) --ignore-not-found

test:
	go test ./...

integration-test:
	@set -e; \
	token="$${OPENBAO_TOKEN:-$$(kubectl get secret $(TOKEN_SECRET) --namespace $(APP_NAMESPACE) -o jsonpath='{.data.OPENBAO_TOKEN}' 2>/dev/null | openssl base64 -d -A)}"; \
	test -n "$$token" || { echo "Set OPENBAO_TOKEN or deploy the app Secret first" >&2; exit 1; }; \
	OPENBAO_TOKEN="$$token" $(MAKE) up; \
	unset token; \
	app_pf=; mock_pf=; \
	cleanup() { if [[ -n "$$app_pf" ]]; then kill "$$app_pf" >/dev/null 2>&1 || true; wait "$$app_pf" >/dev/null 2>&1 || true; fi; if [[ -n "$$mock_pf" ]]; then kill "$$mock_pf" >/dev/null 2>&1 || true; wait "$$mock_pf" >/dev/null 2>&1 || true; fi; kubectl delete --namespace $(APP_NAMESPACE) -f deploy/test/mock-oauth2-server.yaml --ignore-not-found >/dev/null 2>&1 || true; }; \
	trap cleanup EXIT; \
	kubectl apply --namespace $(APP_NAMESPACE) -f deploy/test/mock-oauth2-server.yaml; \
	kubectl rollout status deployment/mock-oauth2-server --namespace $(APP_NAMESPACE) --timeout=120s; \
	kubectl port-forward --namespace $(APP_NAMESPACE) service/$(RELEASE) $(INTEGRATION_PORT):8080 >/dev/null 2>&1 & app_pf=$$!; \
	kubectl port-forward --namespace $(APP_NAMESPACE) service/mock-oauth2-server $(MOCK_OAUTH_PORT):8080 >/dev/null 2>&1 & mock_pf=$$!; \
	for attempt in $$(seq 1 30); do if curl -fsS http://127.0.0.1:$(INTEGRATION_PORT)/health >/dev/null 2>&1; then break; fi; sleep 1; done; \
	curl -fsS http://127.0.0.1:$(INTEGRATION_PORT)/health >/dev/null 2>&1; \
	curl -fsS http://127.0.0.1:$(MOCK_OAUTH_PORT)/isalive >/dev/null 2>&1; \
	INTEGRATION_BASE_URL=http://127.0.0.1:$(INTEGRATION_PORT) \
	MOCK_OAUTH_BASE_URL=http://127.0.0.1:$(MOCK_OAUTH_PORT) \
	MOCK_OIDC_ISSUER_URL=http://mock-oauth2-server.$(APP_NAMESPACE).svc.cluster.local:8080/default \
	go test -count=1 -run '^TestIntegrationOAuthFlow$$' ./tests/integration

perf-test:
	@command -v k6 >/dev/null 2>&1 || { echo "k6 is required (macOS: brew install k6)" >&2; exit 1; }
	@set -e; \
	results="$$(mktemp -d)"; app_pf=; status=0; \
	cleanup() { if [[ -n "$$app_pf" ]]; then kill "$$app_pf" >/dev/null 2>&1 || true; wait "$$app_pf" >/dev/null 2>&1 || true; fi; rm -rf "$$results"; }; \
	trap cleanup EXIT; \
	kubectl port-forward --namespace $(APP_NAMESPACE) service/$(RELEASE) $(PERF_PORT):8080 >/dev/null 2>&1 & app_pf=$$!; \
	ready=0; for attempt in $$(seq 1 30); do if curl -fsS http://127.0.0.1:$(PERF_PORT)/health >/dev/null 2>&1; then ready=1; break; fi; sleep 1; done; \
	if [[ "$$ready" != 1 ]]; then echo "service port-forward did not become ready" >&2; exit 1; fi; \
	for vus in $(PERF_LEVELS); do \
	  if ! k6 run --vus "$$vus" --duration "$(PERF_DURATION)" \
	    --summary-export "$$results/summary-$$vus.json" \
	    -e BASE_URL=http://127.0.0.1:$(PERF_PORT) \
	    -e PROVIDER=integration-test -e USER=test-user \
	    perf/token_retrieval.js; then status=1; fi; \
	done; \
	python3 perf/generate_report.py --results-dir "$$results" \
	  --levels "$(PERF_LEVELS)" --duration "$(PERF_DURATION)" --output "$(PERF_REPORT)"; \
	exit "$$status"
