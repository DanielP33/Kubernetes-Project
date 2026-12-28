#!/usr/bin/env bash
# Regression checks for disposable GitHub-hosted CI; never run on a live cluster.
set -Eeuo pipefail
umask 077

CONTEXT=kind-portfolio-kube-lab
NS=portfolio-kube-lab
ROOT="$(cd -- "$(dirname -- "$0")/.." && pwd)"
RUN="$ROOT/kubeproject/run.sh"
TMP="$(mktemp -d)"
PF_PID=""
cleanup() {
  if [[ -n "$PF_PID" ]]; then
    kill "$PF_PID" 2>/dev/null || true
    wait "$PF_PID" 2>/dev/null || true
  fi
  rm -rf -- "$TMP"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

[[ "${GITHUB_ACTIONS:-}" == true ]] || fail "CI-only regression script."
[[ $# -eq 1 && "$1" =~ ^(guards|runtime|teardown)$ ]] || fail "Use guards, runtime or teardown."
kind get clusters | grep -Fxq portfolio-kube-lab || fail "Disposable Kind cluster missing."
k=(kubectl --context "$CONTEXT")
kn() { "${k[@]}" -n "$NS" "$@"; }

expect_rejection() {
  local expected="$1"
  shift
  local output
  if output="$("$@" 2>&1)"; then
    fail "Expected rejection: $expected"
  fi
  [[ "$output" == *"$expected"* ]] || fail "Unexpected rejection (wanted $expected): $output"
  printf 'PASS: rejected %s\n' "$expected"
}

guards() {
  # These guards must return before accessing any cluster.
  expect_rejection 'Only the dedicated local Kind context' bash "$RUN" deploy --context another-cluster
  expect_rejection 'Deletion requires --confirm-delete' bash "$RUN" teardown --context "$CONTEXT"
  expect_rejection 'Usage:' bash "$RUN" status --context "$CONTEXT" --confirm-delete
  expect_rejection 'Usage:' bash "$RUN" unknown --context "$CONTEXT"
  expect_rejection 'Usage:' bash "$RUN" deploy

  # A context with the expected name but the wrong API server must not be used.
  local fake="$TMP/fake-kubeconfig.yaml"
  kubectl --kubeconfig "$fake" config set-cluster fake --server=https://192.0.2.1:6443 >/dev/null
  kubectl --kubeconfig "$fake" config set-context "$CONTEXT" --cluster=fake >/dev/null
  kubectl --kubeconfig "$fake" config use-context "$CONTEXT" >/dev/null
  expect_rejection 'does not use a loopback Kubernetes API endpoint' \
    env KUBECONFIG="$fake" bash "$RUN" status --context "$CONTEXT"
  kubectl --kubeconfig "$fake" config set-cluster fake --server=https://127.0.0.1:1 >/dev/null
  expect_rejection 'Context endpoint does not match the named local Kind cluster' \
    env KUBECONFIG="$fake" bash "$RUN" status --context "$CONTEXT"

  # Never take ownership of a foreign namespace. This one is made solely for CI.
  [[ -z "$("${k[@]}" get namespace "$NS" --ignore-not-found -o name)" ]] || fail "Unexpected existing namespace in fresh Kind cluster."
  "${k[@]}" create namespace "$NS"
  kn create configmap regression-foreign-sentinel --from-literal=marker=keep
  for action in deploy deploy-apps status smoke smoke-apps; do
    expect_rejection 'Namespace is not labelled as this lab' bash "$RUN" "$action" --context "$CONTEXT"
  done
  expect_rejection 'Namespace is not labelled as this lab' bash "$RUN" teardown --context "$CONTEXT" --confirm-delete
  [[ "$(kn get configmap regression-foreign-sentinel -o 'jsonpath={.data.marker}')" == keep ]] || fail "Foreign data changed."
  [[ -z "$(kn get secret postgres-auth nginx-tls --ignore-not-found -o name)" ]] || fail "Foreign namespace was modified."
  [[ -z "$(kn get deployments -o name)" ]] || fail "Foreign namespace gained workloads."
  printf 'PASS: unowned namespace and data preserved\n'
  "${k[@]}" delete namespace "$NS" --wait=true --timeout=120s

  # A sentinel outside the lab must survive the production teardown entry point.
  "${k[@]}" -n default create configmap regression-default-sentinel --from-literal=marker=keep
}

runtime() {
  local auth_before tls_before pvc_before auth_after tls_after pvc_after
  auth_before="$(kn get secret postgres-auth -o 'jsonpath={.metadata.uid}/{.metadata.resourceVersion}')"
  tls_before="$(kn get secret nginx-tls -o 'jsonpath={.metadata.uid}/{.metadata.resourceVersion}')"
  pvc_before="$(kn get pvc postgres-data -o 'jsonpath={.metadata.uid}')"
  [[ -n "$auth_before" && -n "$tls_before" && -n "$pvc_before" ]] || fail "Missing identity metadata."

  # Only a synthetic row is written, in the disposable test database.
  kn exec deployment/postgres -- sh -ec '
    PGPASSWORD="$POSTGRES_PASSWORD" psql -v ON_ERROR_STOP=1 -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "CREATE TABLE regression_probe (marker int PRIMARY KEY); INSERT INTO regression_probe VALUES (7);"
  '
  bash "$RUN" deploy --context "$CONTEXT"
  auth_after="$(kn get secret postgres-auth -o 'jsonpath={.metadata.uid}/{.metadata.resourceVersion}')"
  tls_after="$(kn get secret nginx-tls -o 'jsonpath={.metadata.uid}/{.metadata.resourceVersion}')"
  pvc_after="$(kn get pvc postgres-data -o 'jsonpath={.metadata.uid}')"
  [[ "$auth_before" == "$auth_after" && "$tls_before" == "$tls_after" ]] || fail "Redeploy regenerated or mutated Secrets."
  [[ "$pvc_before" == "$pvc_after" ]] || fail "Redeploy replaced the PVC."
  [[ "$(kn exec deployment/postgres -- sh -ec 'PGPASSWORD="$POSTGRES_PASSWORD" psql -v ON_ERROR_STOP=1 -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -At -c "SELECT marker FROM regression_probe"')" == 7 ]] \
    || fail "Synthetic row disappeared after redeploy."
  printf 'PASS: idempotent deploy preserved Secrets, PVC and data\n'
  bash "$RUN" smoke --context "$CONTEXT"

  # Runtime assertion, separate from the YAML structural validator.
  kn get svc -o json | python3 -c '
import json, sys
services = {s["metadata"]["name"]: s["spec"] for s in json.load(sys.stdin)["items"]}
assert set(services) == {"postgres-service", "demo-service", "nginx-service"}, services.keys()
for name, spec in services.items():
    assert spec.get("type") == "ClusterIP", name
    assert spec.get("clusterIP") not in (None, "", "None"), name
    assert not spec.get("externalIPs"), name
    assert all(not port.get("nodePort") for port in spec["ports"]), name
print("PASS: all runtime Services are private ClusterIP without exposed node ports")
'

  # Positive TLS verification then negative hostname verification on the same
  # local forward and same trusted certificate. No external DNS/network target.
  kn get secret nginx-tls -o 'jsonpath={.data.tls\.crt}' \
    | openssl base64 -d -A > "$TMP/ca.crt"
  "${k[@]}" -n "$NS" port-forward --address 127.0.0.1 svc/nginx-service :443 > "$TMP/forward.log" 2>&1 &
  PF_PID="$!"
  local port=""
  for _ in {1..20}; do
    kill -0 "$PF_PID" 2>/dev/null || fail "Regression port-forward failed."
    port="$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([1-9][0-9]*\) ->.*$/\1/p' "$TMP/forward.log" | head -n 1)"
    [[ "$port" =~ ^[1-9][0-9]*$ ]] && break
    sleep 1
  done
  [[ "$port" =~ ^[1-9][0-9]*$ ]] || fail "Regression port-forward did not become ready."
  local curl_args=(--fail --silent --show-error --noproxy '*' --cacert "$TMP/ca.crt" --connect-timeout 5 --max-time 10)
  [[ "$(curl "${curl_args[@]}" --resolve "localhost:$port:127.0.0.1" "https://localhost:$port/")" == "portfolio gateway demo" ]] \
    || fail "Positive TLS baseline failed."
  local code=0
  curl "${curl_args[@]}" --resolve "regression.invalid:$port:127.0.0.1" "https://regression.invalid:$port/" >/dev/null 2>"$TMP/tls-error.log" || code="$?"
  [[ "$code" == 60 ]] || fail "Wrong-host certificate test returned $code, expected 60."
  grep -Ei 'subject.*name|hostname|alternative certificate|does not match' "$TMP/tls-error.log" >/dev/null \
    || fail "TLS failure was not attributable to hostname verification."
  printf 'PASS: trusted certificate accepts localhost and rejects wrong hostname\n'
}

teardown() {
  expect_rejection 'Deletion requires --confirm-delete' bash "$RUN" teardown --context "$CONTEXT"
  [[ "$(kn get pvc postgres-data -o 'jsonpath={.status.phase}')" == Bound ]] || fail "Unconfirmed teardown altered lab."
  bash "$RUN" teardown --context "$CONTEXT" --confirm-delete
  [[ -z "$("${k[@]}" get namespace "$NS" --ignore-not-found -o name)" ]] || fail "Lab namespace remains after teardown."
  [[ "$("${k[@]}" -n default get configmap regression-default-sentinel -o 'jsonpath={.data.marker}')" == keep ]] \
    || fail "Outside namespace sentinel altered."
  "${k[@]}" -n default delete configmap regression-default-sentinel
  printf 'PASS: confirmed teardown removed only lab namespace and retained unrelated default namespace data\n'
}

case "$1" in
  guards) guards ;;
  runtime) runtime ;;
  teardown) teardown ;;
esac
