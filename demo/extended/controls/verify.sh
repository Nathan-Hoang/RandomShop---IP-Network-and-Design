#!/usr/bin/env bash
set -euo pipefail

here=$(cd -- "$(dirname -- "$0")" && pwd)
cd "$here"
k=(/usr/local/bin/k3s kubectl)
if (( EUID != 0 )); then k=(sudo "${k[@]}"); fi
n() { "${k[@]}" -n randomshop-controls "$@"; }

check() {
  local expected=$1 client=$2 service=$3 result
  for ((attempt=0; attempt<12; attempt++)); do
    result=$(bash probe.sh "$client" "$service")
    if [[ $result == "$expected"* ]]; then
      printf '%s -> %s: %s\n' "$client" "$service" "$result"
      return 0
    fi
    sleep 1
  done
  printf '%s -> %s: expected %s, got %s\n' "$client" "$service" "$expected" "$result" >&2
  return 1
}

protect() { n apply -f inventory-restricted.yaml -f egress-restricted.yaml; }
trap protect EXIT

printf '\nInventory reachability baseline\n'
n apply -f inventory-baseline.yaml
check 'HTTP 200' dev-probe inventory
check 'HTTP 200' inventory-worker inventory

printf '\nInventory reachability mitigation\n'
n apply -f inventory-restricted.yaml
check 'Transport error: TimeoutError' dev-probe inventory
check 'HTTP 200' inventory-worker inventory

printf '\nOutbound reachability baseline\n'
n apply -f egress-baseline.yaml
check 'TCP connected' egress-probe approved
check 'TCP connected' egress-probe alternate

printf '\nOutbound reachability mitigation\n'
n apply -f egress-restricted.yaml
check 'Transport error: TimeoutError' egress-probe alternate
check 'TCP connected' egress-probe approved

printf '\nCilium verdicts from the test clients\n'
for client in dev-probe egress-probe; do
  "${k[@]}" -n kube-system exec ds/cilium -c cilium-agent -- hubble observe \
    --server unix:///var/run/cilium/hubble.sock --from-pod "randomshop-controls/$client" \
    --type policy-verdict --last 12
done
