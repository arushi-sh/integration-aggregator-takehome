# Project usage

This guide covers the local service, Minikube deployment, API, tests, and live
GitHub OAuth demo. Assignment requirements remain in the root `README.md`.

## Prerequisites

- Go version specified by `go.mod`
- Docker Desktop, running before Minikube
- Minikube and `kubectl`
- Helm
- k6 for the performance test (`brew install k6` on macOS)
- `curl` and `jq` for the examples below

The local cluster must already have OpenBao reachable at
`http://openbao.openbao.svc.cluster.local:8200`, the oauthapp secrets engine
enabled at `oauth2/`, and a least-privilege service token. Local `make up`
deploys the Go service; it does not install or change OpenBao. The script
`ci/provision-openbao.sh` is for a disposable CI cluster only.

## Environment configuration

| Variable | Default | Purpose |
|---|---|---|
| `HTTP_ADDR` | `:8080` | HTTP listener address |
| `OPENBAO_ADDR` | `http://127.0.0.1:8200` | OpenBao API address |
| `OPENBAO_TOKEN` | none | OpenBao service token; required for OpenBao operations |
| `OAUTH_REDIRECT_URL` | `http://localhost:8080/callback` | OAuth callback URL |

For a first deployment, export the service token issued by your local OpenBao
setup. Do not use or commit a real token in a command file:

```sh
export OPENBAO_TOKEN="<least-privilege OpenBao service token>"
```

After `make up` creates the Kubernetes Secret, the token can be restored to
the shell without printing it:

```sh
export OPENBAO_TOKEN="$(kubectl get secret integration-aggregator-openbao \
  -n integration-aggregator \
  -o jsonpath='{.data.OPENBAO_TOKEN}' | openssl base64 -d -A)"
```

## Running with Makefile

```sh
make build             # Build the service image
make up                # Start Minikube if needed and deploy/upgrade the app
make test              # Run Go unit tests
make integration-test  # Run the live mock-OIDC/OpenBao integration test
make perf-test         # Load-test the token retrieval flow
make down              # Remove the app release and app token Secret
```

`make up` requires `OPENBAO_TOKEN`. It builds the app image, loads it into
Minikube, creates or updates the app Secret, and installs or upgrades the
application Helm chart. It leaves the OpenBao release and namespace alone.
`make down` removes only the application release, its token Secret, and the
temporary mock OIDC resources.

## Docker and Minikube deployment

Start Docker Desktop, then start or check Minikube and deploy the service:

```sh
minikube start
minikube status
export OPENBAO_TOKEN="<least-privilege OpenBao service token>"
make up
kubectl get pods -n integration-aggregator
kubectl port-forward -n integration-aggregator \
  service/integration-aggregator 8080:8080
```

`make up` builds the multi-stage Docker image and loads it into Minikube before
Helm deploys the chart. To build the image without deploying it:

```sh
docker build -t integration-aggregator:local .
```

In another terminal, check the health endpoint:

```sh
curl -fsS http://127.0.0.1:8080/health
```

## API usage

Register a provider. Client credentials are sent to the API and stored by
OpenBao; the response does not return the client secret:

```sh
export GITHUB_CLIENT_ID="<GitHub OAuth client ID>"
export GITHUB_CLIENT_SECRET="<GitHub OAuth client secret>"
jq -n --arg id "$GITHUB_CLIENT_ID" --arg secret "$GITHUB_CLIENT_SECRET" \
  '{name:"github", provider:"github", client_id:$id, client_secret:$secret}' |
  curl -fsS -X POST http://127.0.0.1:8080/providers \
    -H 'Content-Type: application/json' --data-binary @-
```

Start the user consent flow. The response contains an authorization URL and
state; open the URL in a browser:

```sh
connect="$(curl -fsS -X POST \
  http://127.0.0.1:8080/providers/github/users/demo-user/connect)"
open "$(printf '%s' "$connect" | jq -r .auth_url)"
```

After consent, GitHub redirects to `/callback`; the service passes the code
to OpenBao for exchange. Request a token asynchronously and poll the request
ID from the `202` response:

```sh
request="$(curl -fsS http://127.0.0.1:8080/github/demo-user)"
request_id="$(printf '%s' "$request" | jq -r .request_id)"
while :; do
  result="$(curl -fsS "http://127.0.0.1:8080/requests/$request_id")"
  status="$(printf '%s' "$result" | jq -r .status)"
  if [ "$status" = completed ]; then
    printf '%s' "$result" | jq '{status, result:{access_token:"[REDACTED]"}}'
    break
  fi
  if [ "$status" = failed ]; then
    printf '%s\n' 'Token retrieval failed' >&2
    break
  fi
  sleep 0.2
done
```

The endpoints are `GET /health`, `POST /providers`,
`POST /providers/{provider}/users/{user}/connect`, `GET /callback`,
`GET /{provider}/{user}`, and `GET /requests/{id}`. The token appears only in
the completed token request response. Do not paste token values into logs,
screenshots, or recordings.

## Unit and integration testing

```sh
make test
helm lint deploy/helm/integration-aggregator
make integration-test
```

The integration test requires a working Minikube cluster, the OpenBao plugin
enabled at `oauth2/`, and the service token Secret (or `OPENBAO_TOKEN` in the
shell). It deploys a temporary `mock-oauth2-server`, registers a generated
OIDC provider through `POST /providers`, performs the authorization redirect
and callback, and polls for a token returned by the real OpenBao plugin. The
test client ID and secret are generated in memory. The mock resources and
port-forwards are removed when the test exits.

GitHub Actions provisions its own disposable Minikube and OpenBao setup, runs
the same integration test, and uploads the integration log and performance
report as workflow artifacts. It publishes the app image and Helm chart to
GHCR on successful pushes to `main`.

## Performance testing

Run `make integration-test` first so the `integration-test/test-user`
credential exists in OpenBao. Then run:

```sh
make perf-test
```

The k6 test sends asynchronous token requests and polls them to completion for
20 seconds at 1, 5, and 10 virtual users. It writes p50/p95 end-to-end latency,
successful flows per second, and success rate to `perf/REPORT.md`. Latency is
recorded only for completed responses containing an access token; tokens are
never included in the report.

## GitHub OAuth demo

Create a GitHub OAuth App and set its callback URL to
`http://localhost:8080/callback`. Keep its client ID and secret in shell
environment variables as shown above. Start the app port-forward, register
the provider, then run the connect command and complete consent in the
browser. The callback completes the exchange through OpenBao. The API example
above requests the token and polls until completion.

For a committed terminal transcript or recording, redact the access token,
client secret, and OpenBao service token. The automated local OIDC test proves
the CI flow but does not replace the real GitHub consent demonstration.
