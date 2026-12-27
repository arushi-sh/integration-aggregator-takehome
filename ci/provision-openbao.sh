#!/usr/bin/env bash
set -euo pipefail
umask 077

readonly namespace=openbao
readonly plugin_image='ghcr.io/openbao/openbao-plugin-secrets-oauthapp:v3.4.3@sha256:34dc0981da7ed95a8da79e6251d06cdbd6edecdb9e7bd33904c088e19ec6996c'
readonly image_tag='integration-aggregator-openbao-ci:2.7.4'
readonly work_dir="$(mktemp -d)"
token_file="$(mktemp)"
container_id=''
cleanup() {
  if [[ -n "$container_id" ]]; then
    docker rm "$container_id" >/dev/null 2>&1 || true
  fi
  rm -rf "$work_dir"
  rm -f "$token_file"
}
trap cleanup EXIT

docker pull --platform linux/amd64 "$plugin_image"
entrypoint="$(docker image inspect "$plugin_image" --format '{{json .Config.Entrypoint}}' | jq -r '.[0] // empty')"
if [[ -z "$entrypoint" || "$entrypoint" != /* ]]; then
  echo 'oauthapp OCI image did not declare an absolute plugin entrypoint' >&2
  exit 1
fi
container_id="$(docker create --platform linux/amd64 "$plugin_image")"
docker cp "${container_id}:${entrypoint}" "$work_dir/oauthapp"
docker rm "$container_id" >/dev/null
container_id=''

cat >"$work_dir/Dockerfile" <<'DOCKERFILE'
FROM ghcr.io/openbao/openbao:2.7.4
RUN mkdir -p /openbao/plugins
COPY --chmod=0755 oauthapp /openbao/plugins/oauthapp
DOCKERFILE
docker build --platform linux/amd64 --tag "$image_tag" "$work_dir"
minikube image load "$image_tag"

helm repo add openbao https://openbao.github.io/openbao-helm --force-update
helm upgrade --install openbao openbao/openbao \
  --namespace "$namespace" \
  --create-namespace \
  --version 0.30.9 \
  --values ci/openbao-values.yaml \
  --wait \
  --timeout 180s
kubectl rollout status statefulset/openbao --namespace "$namespace" --timeout=180s
kubectl wait --namespace "$namespace" --for=condition=Ready pod/openbao-0 --timeout=180s

bao() {
  kubectl exec -i --namespace "$namespace" openbao-0 -- \
    env BAO_ADDR=http://127.0.0.1:8200 BAO_TOKEN=root bao "$@"
}

if ! bao plugin list secret | grep -q 'oauthapp'; then
  echo 'oauthapp was not registered by OpenBao dev plugin mode' >&2
  exit 1
fi
bao secrets enable -path=oauth2 oauthapp
if ! bao secrets list | grep -q '^oauth2/'; then
  echo 'oauth2/ secrets engine did not appear in OpenBao' >&2
  exit 1
fi

kubectl create namespace integration-aggregator --dry-run=client -o yaml | kubectl apply -f -
bao policy write integration-aggregator - <<'POLICY'
path "oauth2/servers/*" {
  capabilities = ["create", "update"]
}
path "oauth2/auth-code-url" {
  capabilities = ["update"]
}
path "oauth2/creds/*" {
  capabilities = ["create", "update", "read"]
}
POLICY

service_token="$(bao token create -format=json -no-default-policy -policy=integration-aggregator -ttl=1h | jq -er '.auth.client_token')"
echo "::add-mask::${service_token}"
printf '%s' "$service_token" >"$token_file"
unset service_token
kubectl create secret generic integration-aggregator-openbao \
  --namespace integration-aggregator \
  --from-file="OPENBAO_TOKEN=${token_file}" \
  --dry-run=client -o yaml | kubectl apply -f -
