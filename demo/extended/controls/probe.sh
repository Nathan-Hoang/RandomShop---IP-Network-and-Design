#!/usr/bin/env bash
set -euo pipefail

case "${1:-}/${2:-}" in
  dev-probe/inventory|inventory-worker/inventory|egress-probe/approved|egress-probe/alternate) ;;
  *) echo 'Usage: probe.sh {dev-probe|inventory-worker} inventory OR probe.sh egress-probe {approved|alternate}' >&2; exit 2 ;;
esac

k=(/usr/local/bin/k3s kubectl)
if (( EUID != 0 )); then k=(sudo "${k[@]}"); fi

"${k[@]}" -n randomshop-controls exec -i "$1" -c probe -- python3 - "$2" <<'PY'
import http.client
import socket
import sys

target = sys.argv[1]
fixtures = {'approved': '198.18.43.2', 'alternate': '198.18.43.3'}
try:
    if target in fixtures:
        with socket.create_connection((fixtures[target], 443), timeout=3):
            print(f'TCP connected to {fixtures[target]}:443')
    else:
        connection = http.client.HTTPConnection(target, 8080, timeout=3)
        try:
            connection.request('GET', '/')
            print(f'HTTP {connection.getresponse().status}')
        finally:
            connection.close()
except (OSError, http.client.HTTPException) as error:
    print(f'Transport error: {type(error).__name__}: {error}')
PY
