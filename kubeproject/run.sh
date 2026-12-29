#!/usr/bin/env bash
set -Eeuo pipefail

NS=portfolio-kube-lab
LAB_CONTEXT=kind-portfolio-kube-lab
ROOT="$(cd -- "$(dirname -- "$0")" && pwd)"
TMP=""
PF_PID=""

usage() {
  printf 'Usage: bash kubeproject/run.sh {deploy|deploy-apps|status|smoke|smoke-apps|teardown} --context kind-portfolio-kube-lab [--confirm-delete]\n' >&2
  exit 2
}

die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

cleanup() {
  if [[ -n "$PF_PID" ]]; then
    kill "$PF_PID" 2>/dev/null || true
    wait "$PF_PID" 2>/dev/null || true
  fi
  if [[ -n "$TMP" ]]; then
    rm -rf -- "$TMP"
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
umask 077

[[ $# -ge 3 && "$2" == "--context" ]] || usage
ACTION="$1"
CONTEXT="$3"
shift 3
[[ "$ACTION" =~ ^(deploy|deploy-apps|status|smoke|smoke-apps|teardown)$ ]] || usage
[[ "$CONTEXT" == "$LAB_CONTEXT" ]] || die "Only the dedicated local Kind context $LAB_CONTEXT is permitted."
if [[ "$ACTION" == teardown ]]; then
  [[ $# -eq 1 && "$1" == "--confirm-delete" ]] || die "Deletion requires --confirm-delete. This deletes the lab PVC and its data."
else
  [[ $# -eq 0 ]] || usage
fi

command -v kubectl >/dev/null || die "kubectl is required."
command -v kind >/dev/null || die "Kind is required."
kubectl config get-contexts "$CONTEXT" -o name | grep -Fxq "$CONTEXT" || die "Create the named Kind cluster first."
# A context name alone does not establish that the target is our disposable cluster.
# Inspect local kubeconfig and Kind metadata before making any Kubernetes API call.
server="$(kubectl config view --context "$CONTEXT" --minify -o 'jsonpath={.clusters[0].cluster.server}')" \
  || die "Unable to inspect context endpoint."
[[ "$server" =~ ^https://(127\.0\.0\.1|localhost|\[::1\]):[1-9][0-9]*$ ]] \
  || die "The selected context does not use a loopback Kubernetes API endpoint."
kind_server="$(kind get kubeconfig --name portfolio-kube-lab | sed -n 's/^[[:space:]]*server:[[:space:]]*//p')" \
  || die "Unable to inspect the named local Kind cluster."
[[ -n "$kind_server" && "$server" == "$kind_server" ]] \
  || die "Context endpoint does not match the named local Kind cluster."
K=(kubectl --context "$CONTEXT")
kn() { "${K[@]}" -n "$NS" "$@"; }

namespace_exists() {
  local name
  name="$("${K[@]}" get namespace "$NS" --ignore-not-found -o name)" || die "Unable to inspect namespace."
  [[ "$name" == "namespace/$NS" ]]
}

assert_owned() {
  local label
  label="$("${K[@]}" get namespace "$NS" -o 'jsonpath={.metadata.labels.app\.kubernetes\.io/part-of}')"
  [[ "$label" == "$NS" ]] || die "Namespace is not labelled as this lab; refusing to modify or delete it."
}

secret_exists() {
  local name
  name="$(kn get secret "$1" --ignore-not-found -o name)" || die "Unable to inspect Secret $1."
  [[ "$name" == "secret/$1" ]]
}

wait_core() {
  for workload in demo postgres nginx-proxy; do
    kn rollout status "deployment/$workload" --timeout=240s
  done
}

deploy() {
  command -v openssl >/dev/null || die "OpenSSL is required."
  if ! namespace_exists; then
    "${K[@]}" create -f "$ROOT/namespace.yaml"
  fi
  assert_owned
  TMP="$(mktemp -d)"
  if ! secret_exists postgres-auth; then
    openssl rand -hex 32 | tr -d '\n' > "$TMP/password"
    kn create secret generic postgres-auth \
      --from-literal=POSTGRES_DB=labdb \
      --from-literal=POSTGRES_USER=labuser \
      --from-file=POSTGRES_PASSWORD="$TMP/password"
  fi
  if ! secret_exists nginx-tls; then
    openssl req -x509 -nodes -days 30 -newkey rsa:2048 \
      -keyout "$TMP/tls.key" -out "$TMP/tls.crt" \
      -subj '/CN=localhost' \
      -addext 'subjectAltName=DNS:localhost,IP:127.0.0.1'
    kn create secret tls nginx-tls --cert="$TMP/tls.crt" --key="$TMP/tls.key"
  fi
  kn apply -f "$ROOT/postgres-deployment.yaml" -f "$ROOT/demo-deployment.yaml"
  kn rollout status deployment/demo --timeout=240s
  kn apply -f "$ROOT/nginx-configmap.yaml" -f "$ROOT/nginx-deployment.yaml"
  wait_core
  kn get pods,svc,pvc
}

smoke() {
  command -v curl >/dev/null || die "curl is required."
  command -v openssl >/dev/null || die "OpenSSL is required."
  wait_core
  TMP="$(mktemp -d)"
  kn get secret nginx-tls -o 'jsonpath={.data.tls\.crt}' \
    | openssl base64 -d -A > "$TMP/ca.crt"
  local port=""
  # Launch kubectl itself (not a shell function) so cleanup reaps the actual forward.
  # An empty host port lets kubectl allocate an unused ephemeral port.
  "${K[@]}" -n "$NS" port-forward --address 127.0.0.1 svc/nginx-service :443 > "$TMP/forward.log" 2>&1 &
  PF_PID="$!"
  for _ in {1..20}; do
    kill -0 "$PF_PID" 2>/dev/null || { cat "$TMP/forward.log" >&2; die "Port-forward failed."; }
    port="$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([1-9][0-9]*\) ->.*$/\1/p' "$TMP/forward.log" | head -n 1)"
    if [[ "$port" =~ ^[1-9][0-9]*$ ]]; then
      break
    fi
    sleep 1
  done
  [[ "$port" =~ ^[1-9][0-9]*$ ]] || die "Port-forward did not become ready."
  kill -0 "$PF_PID" 2>/dev/null || die "Port-forward stopped."
  response="$(curl --fail --silent --show-error --noproxy '*' --cacert "$TMP/ca.crt" \
    --resolve "localhost:$port:127.0.0.1" --connect-timeout 5 --max-time 10 "https://localhost:$port/")"
  [[ "$response" == "portfolio gateway demo" ]] || die "Unexpected HTTPS response."
  printf 'PASS: gateway TLS and upstream response\n'

  result="$(kn exec deployment/postgres -- sh -ec \
    'PGPASSWORD="$POSTGRES_PASSWORD" psql -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -At -c "SELECT 1"')"
  [[ "$result" == "1" ]] || die "Unexpected SQL response."
  [[ "$(kn get pvc postgres-data -o 'jsonpath={.status.phase}')" == Bound ]] || die "Database volume is not bound."
  printf 'PASS: PostgreSQL query and bound PVC\n'
}

source "$ROOT/apps/lifecycle.sh"

case "$ACTION" in
  deploy) deploy ;;
  deploy-apps) deploy_apps ;;
  status) assert_owned; kn get pods,svc,pvc ;;
  smoke) assert_owned; smoke ;;
  smoke-apps) assert_owned; smoke_apps ;;
  teardown) assert_owned; "${K[@]}" delete namespace "$NS" --wait=true --timeout=120s ;;
esac
