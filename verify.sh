#!/usr/bin/env bash
set -euo pipefail

if (( EUID != 0 )); then
  printf 'Run sudo bash verify.sh on the lab VM.\n' >&2
  exit 1
fi
k() { /usr/local/bin/k3s kubectl "$@"; }

k wait --for=condition=Ready node --all --timeout=120s
for workload in frontend/web backend/api data/redis dev/test-client kube-system/hubble-relay kube-system/hubble-ui; do
  k -n "${workload%/*}" rollout status "deployment/${workload#*/}" --timeout=180s
done
node_ip=$(k get nodes -o 'jsonpath={.items[0].status.addresses[?(@.type=="InternalIP")].address}')
shop_url=${SHOP_URL:-http://$node_ip}
catalog=$(curl -fsS --retry 8 --retry-delay 2 --max-time 8 "$shop_url/products")
product=$(python3 -c 'import json,sys; items=json.load(sys.stdin)["products"]; assert items; print(items[0]["id"])' <<< "$catalog")
printf 'PASS: storefront catalog is reachable\n'

api_url=http://api.backend.svc.cluster.local.:8080
check_frontend_http() {
  local path=$1 expected=$2 response
  response=$(k -n frontend exec deploy/web -- wget -T 5 -S -O /dev/null "$api_url$path" 2>&1 || true)
  if ! grep -Eq "HTTP/[0-9.]+[[:space:]]+$expected([[:space:]]|$)" <<< "$response"; then
    printf 'Expected HTTP %s for %s. Output:\n%s\n' "$expected" "$path" "$response" >&2
    return 1
  fi
  printf 'PASS: frontend GET %s returns HTTP %s\n' "$path" "$expected"
}
check_frontend_http /products 200
check_frontend_http /admin 403

admin_result=$(curl -sS --max-time 8 --write-out '\n%{http_code}' "$shop_url/admin")
if [[ "${admin_result##*$'\n'}" != 403 ]] || ! python3 -c 'import json,sys; response=json.load(sys.stdin); assert response["status"]==403 and response["error"]=="Forbidden"' <<< "${admin_result%$'\n'*}"; then
  printf 'Expected the public /admin endpoint to return HTTP 403 and a JSON error.\n' >&2
  exit 1
fi
printf 'PASS: public /admin returns a JSON denial with HTTP 403\n'

k -n dev exec -i deploy/test-client -- python3 - <<'PY'
import socket

for host, port in [("api.backend.svc.cluster.local.", 8080), ("redis.data.svc.cluster.local.", 6379)]:
    ip = socket.gethostbyname(host)
    try:
        with socket.create_connection((ip, port), timeout=3):
            raise SystemExit(f"Unexpected connection from dev to {host}:{port}")
    except TimeoutError:
        print(f"PASS: dev DNS resolved {host}; TCP {port} timed out")
PY

order_file=$(mktemp)
trap 'rm -f -- "$order_file"' EXIT
payload=$(python3 -c 'import json,sys; print(json.dumps({"product": sys.argv[1]}))' "$product")
status=$(curl -sS --max-time 15 --output "$order_file" --write-out '%{http_code}' \
  -H 'Content-Type: application/json' --data "$payload" "$shop_url/orders")
if [[ "$status" != 201 ]]; then
  printf 'Expected checkout HTTP 201, got %s.\n' "$status" >&2
  cat "$order_file" >&2
  exit 1
fi
order_id=$(python3 -c 'import json,sys,uuid; order=json.load(sys.stdin); assert order["payment"].startswith("mock-"); print(uuid.UUID(order["id"]))' < "$order_file")
stored=$(k -n data exec deploy/redis -- redis-cli EXISTS "randomshop:order:$order_id")
[[ "$stored" == 1 ]] || { printf 'Order missing in Redis: %s\n' "$order_id" >&2; exit 1; }
printf 'PASS: checkout returned HTTP 201 and Redis stored the mock order\n'

k -n backend exec -i deploy/api -- python3 - <<'PY'
import socket

host = "other.randomshop.test."
ip = socket.gethostbyname(host)
assert ip == "198.18.42.3", f"Unexpected DNS result: {ip}"
try:
    with socket.create_connection((ip, 443), timeout=3):
        raise SystemExit(f"Unexpected API connection to {host}:443")
except TimeoutError:
    print(f"PASS: comparison gateway resolves to {ip}; TCP 443 timed out")
PY

curl -fsS --retry 8 --retry-delay 2 --max-time 5 http://127.0.0.1:12000/ -o /dev/null
printf 'PASS: Hubble UI responds on VM loopback port 12000\n'
