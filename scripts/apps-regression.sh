#!/usr/bin/env bash
# Synthetic file/secret and persistence checks in a disposable CI runner only.
set -Eeuo pipefail
umask 077
[[ "${GITHUB_ACTIONS:-}" == true ]] || { echo "CI-only"; exit 1; }
ROOT="$(cd -- "$(dirname -- "$0")/.." && pwd)"
context=kind-portfolio-kube-lab
ns=portfolio-kube-lab
run=(bash "$ROOT/kubeproject/run.sh")
"${run[@]}" status --context "$context" >/dev/null
k=(kubectl --context "$context" -n "$ns")
tmp="$(mktemp -d)"
pid=""
cleanup() {
  if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
  rm -rf "$tmp"
}
trap cleanup EXIT
"${k[@]}" get secret apps-tls -o 'jsonpath={.data.tls\.crt}' | openssl base64 -d -A > "$tmp/ca.crt"
"${k[@]}" port-forward --address 127.0.0.1 svc/apps-gateway-service 18443:443 > "$tmp/forward" 2>&1 &
pid=$!
for _ in {1..30}; do
  kill -0 "$pid" 2>/dev/null || exit 1
  grep -q '^Forwarding from 127.0.0.1:' "$tmp/forward" && break
  sleep 1
done
grep -q '^Forwarding from 127.0.0.1:' "$tmp/forward"
curl_args=(--fail --silent --show-error --noproxy '*' --cacert "$tmp/ca.crt" --connect-timeout 5 --max-time 30 --resolve plik.localhost:18443:127.0.0.1 --resolve secret.localhost:18443:127.0.0.1)
printf 'synthetic portfolio fixture\n' > "$tmp/probe.txt"
url="$(curl "${curl_args[@]}" --upload-file "$tmp/probe.txt" https://plik.localhost:18443/)"
[[ "$url" =~ ^https://plik\.localhost:18443/file/[a-zA-Z0-9_-]+/[a-zA-Z0-9_-]+/probe\.txt$ ]]
curl "${curl_args[@]}" "$url" > "$tmp/fetched.txt"
cmp "$tmp/probe.txt" "$tmp/fetched.txt"
# Create a disposable one-time secret using the maintained compatibility API.
curl "${curl_args[@]}" -H 'Accept: application/json' --data-urlencode 'secret=synthetic-ci-value' --data 'ttl=3600' https://secret.localhost:18443/api/v1/share > "$tmp/shared.json"
key="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["secret_key"])' "$tmp/shared.json")"
[[ "$key" =~ ^[A-Za-z0-9_-]+$ ]]
# Restart only the file app/store; the gateway remains alive and DNS/service IPs stay stable.
"${k[@]}" rollout restart deployment/plik deployment/valkey
"${k[@]}" rollout status deployment/plik --timeout=240s
"${k[@]}" rollout status deployment/valkey --timeout=240s
for _ in {1..10}; do
  if curl "${curl_args[@]}" "$url" > "$tmp/fetched.txt"; then break; fi
  sleep 2
done
cmp "$tmp/probe.txt" "$tmp/fetched.txt"
# Wait for the secret web process to reconnect (Valkey stores data on PVC).
"${k[@]}" rollout status deployment/secret --timeout=240s
curl "${curl_args[@]}" -H 'Accept: application/json' -X POST "https://secret.localhost:18443/api/v1/secret/$key" > "$tmp/revealed.json"
python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["value"]=="synthetic-ci-value"' "$tmp/revealed.json"
code="$(curl --silent --show-error --noproxy '*' --cacert "$tmp/ca.crt" --resolve secret.localhost:18443:127.0.0.1 -o "$tmp/repeated.json" -w '%{http_code}' -X POST "https://secret.localhost:18443/api/v1/secret/$key")"
[[ "$code" == 404 ]]
echo 'PASS: Plik upload/download survived restart; OTS survived Valkey restart and destroyed revealed message'
# Stop the forward before any gateway rollout.
kill "$pid"; wait "$pid" || true; pid=""
before="$("${k[@]}" get secret wiki-db-auth ejbca-db-auth ots-auth ejbca-keys apps-tls -o json | python3 -c 'import json,sys; print(sorted((i["metadata"]["name"],i["metadata"]["uid"],i["metadata"]["resourceVersion"]) for i in json.load(sys.stdin)["items"]))')"
"${run[@]}" deploy-apps --context "$context"
after="$("${k[@]}" get secret wiki-db-auth ejbca-db-auth ots-auth ejbca-keys apps-tls -o json | python3 -c 'import json,sys; print(sorted((i["metadata"]["name"],i["metadata"]["uid"],i["metadata"]["resourceVersion"]) for i in json.load(sys.stdin)["items"]))')"
[[ "$before" == "$after" ]]
"${run[@]}" smoke-apps --context "$context"
echo 'PASS: application redeploy preserved credentials'
