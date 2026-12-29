# Sourced only by run.sh, after the local Kind endpoint and namespace guard.
# Retain the existing lightweight lab and add the real multi-service stack.
wait_apps() {
  local workload
  for workload in wiki-db ejbca-db valkey plik wiki secret ejbca apps-gateway; do
    kn rollout status "deployment/$workload" --timeout=660s
  done
}

guard_missing_secret() {
  local secret="$1"; shift
  local pvc
  if ! secret_exists "$secret"; then
    for pvc in "$@"; do
      [[ -z "$(kn get pvc "$pvc" --ignore-not-found -o name)" ]] || die "Secret $secret is missing but $pvc exists. Restore its original credentials; refusing to regenerate."
    done
  fi
}

prepare_apps_secrets() {
  local db
  for db in wiki-db ejbca-db; do
    guard_missing_secret "$db-auth" "$db-data"
    if ! secret_exists "$db-auth"; then
      openssl rand -hex 32 | tr -d '\n' > "$TMP/$db-password"
      kn create secret generic "$db-auth" --from-file=password="$TMP/$db-password"
    fi
  done
  guard_missing_secret ots-auth valkey-data
  if ! secret_exists ots-auth; then
    openssl rand -hex 32 | tr -d '\n' > "$TMP/valkey-password"
    openssl rand -hex 32 | tr -d '\n' > "$TMP/ots-secret"
    printf 'redis://:%s@valkey-service:6379/0' "$(cat "$TMP/valkey-password")" > "$TMP/valkey-url"
    kn create secret generic ots-auth --from-file=valkey-password="$TMP/valkey-password" \
      --from-file=secret="$TMP/ots-secret" --from-file=valkey-url="$TMP/valkey-url"
  fi
  guard_missing_secret ejbca-keys ejbca-state ejbca-db-data
  if ! secret_exists ejbca-keys; then
    openssl rand -hex 32 | tr -d '\n' > "$TMP/ejbca-key"
    kn create secret generic ejbca-keys --from-file=encryption-key="$TMP/ejbca-key"
  fi
  if ! secret_exists apps-tls; then
    openssl req -x509 -nodes -days 30 -newkey rsa:2048 \
      -keyout "$TMP/apps.key" -out "$TMP/apps.crt" -subj '/CN=localhost' \
      -addext 'subjectAltName=DNS:localhost,DNS:plik.localhost,DNS:wiki.localhost,DNS:secret.localhost,IP:127.0.0.1' 2>/dev/null
    kn create secret tls apps-tls --cert="$TMP/apps.crt" --key="$TMP/apps.key"
  fi
}

deploy_apps() {
  deploy
  prepare_apps_secrets
  # Start dependencies and wait for them before starting their consumers.
  kn apply -f "$ROOT/apps/databases.yaml" -f "$ROOT/apps/valkey.yaml"
  for workload in wiki-db ejbca-db valkey; do
    kn rollout status "deployment/$workload" --timeout=360s
  done
  kn apply -f "$ROOT/apps/onetimesecret.yaml" -f "$ROOT/apps/plik.yaml" \
    -f "$ROOT/apps/wiki.yaml" -f "$ROOT/apps/ejbca.yaml"
  for workload in plik wiki secret ejbca; do
    kn rollout status "deployment/$workload" --timeout=660s
  done
  kn apply -f "$ROOT/apps/gateway.yaml"
  # Restart the stateless gateway to read updated mounted configuration.
  kn rollout restart deployment/apps-gateway
  wait_apps
  kn get pods,svc,pvc
}

start_local_forward() {
  local workload="$1" mapping="$2" log="$3"
  "${K[@]}" -n "$NS" port-forward --address 127.0.0.1 "$workload" "$mapping" > "$log" 2>&1 &
  PF_PID="$!"
  for _ in {1..30}; do
    kill -0 "$PF_PID" 2>/dev/null || die "Local port-forward failed; check $mapping for conflicts."
    grep -q '^Forwarding from 127.0.0.1:' "$log" && return 0
    sleep 1
  done
  die "Local port-forward did not become ready."
}

stop_local_forward() {
  if [[ -n "$PF_PID" ]]; then
    kill "$PF_PID" 2>/dev/null || true
    wait "$PF_PID" 2>/dev/null || true
    PF_PID=""
  fi
}

smoke_apps() {
  command -v curl >/dev/null || die "curl is required."
  command -v python3 >/dev/null || die "Python 3 is required."
  wait_apps
  TMP="$(mktemp -d)"
  kn get secret apps-tls -o 'jsonpath={.data.tls\.crt}' | openssl base64 -d -A > "$TMP/apps.crt"
  start_local_forward svc/apps-gateway-service 18443:443 "$TMP/apps-forward.log"
  local -a curl_args=(--fail --silent --show-error --noproxy '*' --cacert "$TMP/apps.crt" --connect-timeout 5 --max-time 30)
  local name
  for name in localhost plik.localhost wiki.localhost secret.localhost; do
    curl_args+=(--resolve "$name:18443:127.0.0.1")
  done
  curl "${curl_args[@]}" https://localhost:18443/ > "$TMP/portal" || die "Dashboard HTTPS route failed."
  grep -q 'EJBCA' "$TMP/portal" && grep -q 'OneTimeSecret' "$TMP/portal" || die "Dashboard content is incomplete."
  printf 'PASS: TLS dashboard\n'
  curl "${curl_args[@]}" https://plik.localhost:18443/health > /dev/null || die "Plik HTTPS route failed."
  printf 'PASS: Plik HTTPS route\n'
  curl "${curl_args[@]}" --location --max-redirs 3 --proto-redir '=https' https://wiki.localhost:18443/ > "$TMP/wiki" || die "Wiki.js HTTPS route failed."
  grep -qi 'wiki' "$TMP/wiki" || die "Unexpected Wiki.js response."
  printf 'PASS: Wiki.js HTTPS route\n'
  # OTS 0.27 intentionally rejects forwarded health requests unless the proxy
  # has been explicitly vouched for. The health probe is direct; the public
  # route must serve its application, while private health stays inaccessible.
  curl "${curl_args[@]}" https://secret.localhost:18443/ > "$TMP/secret" || die "OneTimeSecret HTTPS route failed."
  grep -Eiq 'onetime[[:space:]_-]*secret' "$TMP/secret" || die "Unexpected OneTimeSecret response."
  local health_code
  health_code="$(curl --silent --show-error --noproxy '*' --cacert "$TMP/apps.crt" --resolve secret.localhost:18443:127.0.0.1 --connect-timeout 5 --max-time 10 -o "$TMP/health-denied" -w '%{http_code}' https://secret.localhost:18443/health)"
  [[ "$health_code" == 403 ]] || die "OneTimeSecret gateway health should be restricted (received $health_code)."
  printf 'PASS: OneTimeSecret HTTPS route and private health endpoint restriction\n'
  local db
  for db in wiki-db ejbca-db; do
    [[ "$(kn exec "deployment/$db" -- sh -ec 'PGPASSWORD="$POSTGRES_PASSWORD" psql -v ON_ERROR_STOP=1 -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -At -c "SELECT 1"')" == 1 ]] || die "$db query failed."
  done
  [[ "$(kn exec deployment/valkey -- valkey-cli ping)" == PONG ]] || die "Valkey authentication failed."
  for name in wiki-db-data ejbca-db-data plik-data valkey-data ejbca-state; do
    [[ "$(kn get pvc "$name" -o 'jsonpath={.status.phase}')" == Bound ]] || die "$name is not bound."
  done
  printf 'PASS: authenticated databases and all five application volumes\n'
  stop_local_forward
  # EJBCA does not terminate admin TLS at Nginx; keep the certificate handshake intact.
  # WildFly's health endpoint can become ready before the generated TLS
  # listener is usable. Retry the actual certificate exchange, not just TCP.
  # The unauthenticated smoke client need not finish a client-authenticated
  # session, but the peer must present a parseable, currently valid cert.
  local tls_ready=0
  for _ in {1..18}; do
    if [[ -z "$PF_PID" ]] || ! kill -0 "$PF_PID" 2>/dev/null; then
      stop_local_forward
      start_local_forward svc/ejbca-service 19443:8443 "$TMP/ejbca-forward.log"
    fi
    timeout 10 openssl s_client -connect 127.0.0.1:19443 -servername localhost -showcerts </dev/null > "$TMP/ejbca-peer" 2> "$TMP/ejbca-tls.log" || true
    if openssl x509 -in "$TMP/ejbca-peer" -noout -checkend 0 >/dev/null 2>&1; then
      tls_ready=1
      break
    fi
    sleep 5
  done
  if [[ "$tls_ready" != 1 ]]; then
    tail -n 8 "$TMP/ejbca-tls.log" >&2
    tail -n 8 "$TMP/ejbca-forward.log" >&2
    # Listener address/port/state only; never output EJBCA enrollment secrets.
    kn exec deployment/ejbca -- cat /proc/net/tcp /proc/net/tcp6 | awk '$4 == "0A" {print $2,$4}' >&2 || true
    die "EJBCA did not present a valid server certificate on its native TLS port."
  fi
  stop_local_forward
  printf 'PASS: EJBCA ready with direct TLS connection (administrator enrollment is manual)\n'
}
