#!/usr/bin/env bash
set -euo pipefail

here=$(cd -- "$(dirname -- "$0")" && pwd)
host_dir=/opt/randomshop-extended
[[ $EUID == 0 ]] || { echo 'Run with sudo on the K3s VM.' >&2; exit 1; }
k() { /usr/local/bin/k3s kubectl "$@"; }
d() { k -n randomshop-demo "$@"; }
[[ $(k -n kube-system get cm cilium-config -o jsonpath='{.data.kube-proxy-replacement}') == true ]] || {
  echo 'This demo requires Cilium kube-proxy replacement for custom Envoy configuration. See README.md.' >&2
  exit 1
}
if ! k -n kube-system get svc hubble-metrics >/dev/null 2>&1 || ! k get crd ciliumenvoyconfigs.cilium.io >/dev/null 2>&1; then
  bash "$here/enable-hubble-metrics.sh"
fi
k create namespace randomshop-demo --dry-run=client -o yaml | k apply -f -
k create namespace randomshop-controls --dry-run=client -o yaml | k apply -f -
k apply -f "$here/controls/inventory-restricted.yaml" -f "$here/controls/egress-restricted.yaml" -f "$here/controls/workloads.yaml"

install -d -m 0755 "$host_dir"
for name in fixtures.py fixture-net.sh; do install -m 0644 "$here/$name" "$host_dir/$name"; done
for slot in approved alternate; do
  if [[ ! -e $host_dir/$slot.key && ! -e $host_dir/$slot.crt ]]; then
    (umask 077
     openssl req -x509 -newkey rsa:2048 -nodes -days 365 \
       -subj "/CN=$slot.payment-demo.test" -addext "subjectAltName=DNS:$slot.payment-demo.test" \
       -keyout "$host_dir/$slot.key" -out "$host_dir/$slot.crt")
  fi
  test -s "$host_dir/$slot.key" && test -s "$host_dir/$slot.crt"
done
install -m 0644 "$here/payment-fixture.service" /etc/systemd/system/randomshop-demo-payment.service
install -m 0644 "$here/grafana-forward.service" /etc/systemd/system/randomshop-demo-grafana.service
systemctl daemon-reload
systemctl enable randomshop-demo-payment.service randomshop-demo-grafana.service
systemctl restart randomshop-demo-payment.service

d create configmap payment-trust --from-file="payment.crt=$host_dir/approved.crt" --dry-run=client -o yaml | k apply -f -
cluster_dns=$(k -n kube-system get svc kube-dns -o jsonpath='{.spec.clusterIP}')
dns_image=$(k -n kube-system get deploy coredns -o jsonpath='{.spec.template.spec.containers[0].image}')
python3 "$here/generate.py" resolver "$cluster_dns" "$dns_image" | k apply -f -
resolver=$(d get svc demo-dns -o jsonpath='{.spec.clusterIP}')
python3 "$here/observability.py" | k apply -f -
python3 "$here/generate.py" shop "$resolver" | k apply -f -
for app in demo-dns redis api catalog web operations extended-prometheus extended-grafana; do
  d rollout status "deployment/$app" --timeout=420s
done
systemctl restart randomshop-demo-grafana.service
k -n randomshop-controls wait --for=condition=Ready pod inventory inventory-worker dev-probe egress-probe --timeout=120s
echo 'Demo deployment ready. Run sudo bash verify.sh for the five control checks.'
