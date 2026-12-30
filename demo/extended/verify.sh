#!/usr/bin/env bash
set -euo pipefail

[[ $EUID == 0 ]] || { echo 'Run with sudo on the K3s VM.' >&2; exit 1; }
cd -- "$(dirname -- "$0")"
k() { /usr/local/bin/k3s kubectl "$@"; }
d() { k -n randomshop-demo "$@"; }
node_ip=$(k get nodes -o 'jsonpath={.items[0].status.addresses[?(@.type=="InternalIP")].address}')
shop=${DEMO_URL:-http://$node_ip:30081}

http() { curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "$shop/$1"; }
expect() {
  printf '%s: %s\n' "$1" "$3"
  [[ $2 == "$3" ]] || { printf 'Expected %s\n' "$2" >&2; return 1; }
}

bash controls/verify.sh

echo 'Payment destination trust'
ip=$(d exec deploy/api -c api -- python3 -c 'import socket; print(socket.gethostbyname("approved.payment-demo.test"))')
expect 'Approved DNS answer' 198.18.43.2 "$ip"
expect 'Approved checkout' 201 "$(curl -sS --max-time 12 -o /dev/null -w '%{http_code}' \
  -H 'Content-Type: application/json' -d '{"product":"field-pack"}' "$shop/orders")"
tls_status=0
curl -sS --max-time 8 --cacert /opt/randomshop-extended/approved.crt \
  --resolve approved.payment-demo.test:443:198.18.43.3 https://approved.payment-demo.test/ \
  -o /dev/null || tls_status=$?
expect 'Alternate mock certificate check' 60 "$tls_status"

echo 'Cilium HTTP authorization'
expect 'Storefront GET /admin' 403 "$(http admin)"
expect 'Operations GET /admin' 200 "$(d exec deploy/operations -c probe -- python3 -c \
  'import urllib.request; print(urllib.request.urlopen("http://api:8080/admin", timeout=5).status)')"

echo 'Catalog HTTP quota'
restore_catalog() {
  d apply -f catalog-baseline.yaml
  d delete -f catalog-rate-limit.yaml --ignore-not-found
}
trap restore_catalog EXIT
restore_catalog
expect 'Catalog baseline' 200 "$(http products)"
d apply -f catalog-rate-limit.yaml
limited=0
for attempt in 1 2 3; do
  sleep 17
  codes=()
  for request in 1 2 3 4; do codes+=("$(http products)"); done
  printf 'Catalog requests: %s\n' "${codes[*]}"
  if [[ " ${codes[*]} " == *' 200 '* && " ${codes[*]} " == *' 429 '* ]]; then
    limited=1
    break
  fi
done
[[ $limited == 1 ]] || { echo 'Catalog quota did not produce HTTP 429' >&2; exit 1; }
sleep 16
expect 'Catalog after refill' 200 "$(http products)"

echo 'Prometheus and Grafana'
d exec -i deploy/operations -c probe -- python3 - <<'PY'
import json
import time
import urllib.parse
import urllib.request

expressions = [
    ('Envoy quota rejections', 'sum({__name__=~"envoy_.*http_local_rate_limit_rate_limited",job="randomshop-cilium-envoy"})'),
    ('Hubble demo flows', 'sum(hubble_flows_processed_total{source_namespace=~"randomshop-(demo|controls)"})'),
]
for name, expression in expressions:
    url = 'http://extended-prometheus:9090/api/v1/query?' + urllib.parse.urlencode({'query': expression})
    for _ in range(10):
        with urllib.request.urlopen(url, timeout=5) as response:
            series = json.load(response)['data']['result']
        if any(float(item['value'][1]) > 0 for item in series):
            print(f'{name}: scraped successfully')
            break
        time.sleep(3)
    else:
        raise SystemExit(f'No nonzero samples for {name}')
PY
curl -fsS --max-time 7 http://127.0.0.1:13000/api/health >/dev/null
echo 'Grafana health: OK'
