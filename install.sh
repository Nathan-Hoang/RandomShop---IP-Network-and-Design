#!/usr/bin/env bash
set -euo pipefail

repo_dir=$(cd -- "$(dirname -- "$0")" && pwd)
install_dir=/opt/randomshop
k3s_config=/etc/rancher/k3s/config.yaml
proxy_config=99-randomshop-cilium-kube-proxy.yaml
proxy_source="$repo_dir/k3s-config.d/$proxy_config"
proxy_destination="${k3s_config}.d/$proxy_config"
k3s_bin=/usr/local/bin/k3s
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
k3s_version=v1.36.5+k3s1
cilium_version=1.20.5
helm_version=v3.19.0

if (( EUID != 0 )); then
  printf 'Run sudo bash install.sh on a dedicated Ubuntu VM.\n' >&2
  exit 1
fi
for tool in curl openssl python3 ip systemctl tar sha256sum; do
  if ! command -v "$tool" >/dev/null; then
    printf 'Missing prerequisite: %s. See README.md.\n' "$tool" >&2
    exit 1
  fi
done

if [[ -f "$install_dir/.cluster-owned" ]]; then
  cmp -s "$repo_dir/k3s-config.yaml" "$k3s_config" || {
    printf 'The installed K3s config differs from the repository config.\n' >&2
    exit 1
  }
  cmp -s "$proxy_source" "$proxy_destination" || {
    printf 'This release expects Cilium Service forwarding. Use a fresh VM for this installer if your existing lab still runs kube-proxy.\n' >&2
    exit 1
  }
else
  if command -v k3s >/dev/null || [[ -e "$k3s_bin" || -e "$k3s_config" || -e /var/lib/rancher/k3s || -e "$install_dir" ]]; then
    printf 'An existing K3s or RandomShop installation was found. Use a clean VM.\n' >&2
    exit 1
  fi
  python3 - <<'PY'
import ipaddress
import json
import subprocess

networks = [ipaddress.ip_network(cidr) for cidr in ("10.42.0.0/16", "10.43.0.0/16", "198.18.42.0/29", "198.18.43.0/29")]
routes = json.loads(subprocess.check_output(["ip", "-j", "-4", "route", "show", "table", "main"]))
for route in routes:
    destination = route.get("dst", "default")
    if destination == "default":
        continue
    subnet = ipaddress.ip_network(destination, strict=False)
    if any(subnet.overlaps(lab) for lab in networks):
        raise SystemExit(f"Existing route {subnet} overlaps the lab address plan")
PY
  install -D -m 0644 "$repo_dir/k3s-config.yaml" "$k3s_config"
  install -D -m 0644 "$proxy_source" "$proxy_destination"
  install -d -m 0755 "$install_dir"
  touch "$install_dir/.cluster-owned"
fi

case "$(uname -m)" in
  x86_64) arch=amd64 ;;
  aarch64) arch=arm64 ;;
  *) printf 'Supported architectures are x86_64 and arm64.\n' >&2; exit 1 ;;
esac
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
curl -fsSL https://get.k3s.io -o "$scratch/install-k3s.sh"
archive="helm-$helm_version-linux-$arch.tar.gz"
curl -fsSL "https://get.helm.sh/$archive" -o "$scratch/$archive"
curl -fsSL "https://get.helm.sh/$archive.sha256sum" -o "$scratch/$archive.sha256sum"
expected=$(awk 'NR==1 {print $1}' "$scratch/$archive.sha256sum")
printf '%s  %s\n' "$expected" "$scratch/$archive" | sha256sum --check --status
tar -xzf "$scratch/$archive" -C "$scratch" "linux-$arch/helm"
helm="$scratch/linux-$arch/helm"

if [[ ! -x "$k3s_bin" ]]; then
  INSTALL_K3S_VERSION="$k3s_version" sh "$scratch/install-k3s.sh" server
fi
installed_version=$("$k3s_bin" --version | awk 'NR == 1 {print $3}')
if [[ "$installed_version" != "$k3s_version" ]]; then
  printf 'Expected K3s %s, found %s.\n' "$k3s_version" "$installed_version" >&2
  exit 1
fi
systemctl start k3s
for ((attempt=1; attempt<=60; attempt++)); do
  if "$k3s_bin" kubectl get --raw=/readyz >/dev/null 2>&1; then break; fi
  sleep 2
done
"$k3s_bin" kubectl get --raw=/readyz >/dev/null

for ((attempt=1; attempt<=60; attempt++)); do
  node_ip=$("$k3s_bin" kubectl get nodes -o 'jsonpath={.items[*].status.addresses[?(@.type=="InternalIP")].address}' 2>/dev/null || true)
  [[ -n "$node_ip" ]] && break
  sleep 2
done
if [[ -z "$node_ip" || "$node_ip" == *' '* ]]; then
  printf 'Expected one K3s node with an internal IP before installing Cilium.\n' >&2
  exit 1
fi

"$helm" upgrade --install cilium cilium \
  --repo https://helm.cilium.io/ --version "$cilium_version" \
  --namespace kube-system --values "$repo_dir/cilium-values.yaml" \
  --values "$repo_dir/demo/extended/hubble-metrics.yaml" \
  --set-string "k8sServiceHost=$node_ip" --set k8sServicePort=6443 --wait --timeout 10m
"$k3s_bin" kubectl wait --for=condition=Ready node --all --timeout=180s

install -m 0755 "$repo_dir/payment-net.sh" "$install_dir/payment-net.sh"
install -m 0644 "$repo_dir/payment.py" "$install_dir/payment.py"
install -m 0644 "$repo_dir/policies.json" "$install_dir/policies.json"
if [[ ! -e "$install_dir/payment.key" && ! -e "$install_dir/payment.crt" ]]; then
  ( umask 077
    openssl req -x509 -newkey rsa:2048 -nodes -days 365 \
      -subj '/CN=payments.randomshop.test' \
      -addext 'subjectAltName=DNS:payments.randomshop.test,DNS:other.randomshop.test' \
      -keyout "$scratch/payment.key" -out "$scratch/payment.crt"
  )
  install -m 0600 "$scratch/payment.key" "$install_dir/payment.key"
  install -m 0644 "$scratch/payment.crt" "$install_dir/payment.crt"
fi
test -s "$install_dir/payment.key" && test -s "$install_dir/payment.crt" || {
  printf 'The payment certificate and private key must both exist.\n' >&2
  exit 1
}
install -m 0644 "$repo_dir/payment.service" /etc/systemd/system/payment.service
install -m 0644 "$repo_dir/hubble-forward.service" /etc/systemd/system/hubble-forward.service
systemctl daemon-reload
systemctl enable payment.service hubble-forward.service
systemctl restart payment.service

k() { "$k3s_bin" kubectl "$@"; }
k apply -f "$repo_dir/coredns-randomshop.yaml"
k -n kube-system rollout restart deployment/coredns
k -n kube-system rollout status deployment/coredns --timeout=180s
k create namespace backend --dry-run=client -o yaml | k apply -f -
k -n backend create configmap payment-trust \
  --from-file="payment.crt=$install_dir/payment.crt" --dry-run=client -o yaml | k apply -f -
k apply -f "$repo_dir/workloads.json"
k apply -f "$repo_dir/policies.json"
for workload in frontend/web backend/api data/redis dev/test-client; do
  k -n "${workload%/*}" rollout status "deployment/${workload#*/}" --timeout=240s
done
systemctl restart hubble-forward.service
printf '\nRandomShop installed. Run sudo bash verify.sh to run the lab smoke test.\n'
