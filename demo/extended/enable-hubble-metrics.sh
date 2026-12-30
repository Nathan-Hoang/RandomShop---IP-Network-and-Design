#!/usr/bin/env bash
set -euo pipefail

[[ $EUID == 0 ]] || { echo 'Run with sudo on the K3s VM.' >&2; exit 1; }
here=$(cd -- "$(dirname -- "$0")" && pwd)
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
arch=$(uname -m)
case "$arch" in
  x86_64) arch=amd64 ;;
  aarch64) arch=arm64 ;;
  *) echo 'Unsupported architecture.' >&2; exit 1 ;;
esac
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
archive=helm-v3.19.0-linux-$arch.tar.gz
curl -fsSL --retry 3 "https://get.helm.sh/$archive" -o "$work/$archive"
curl -fsSL --retry 3 "https://get.helm.sh/$archive.sha256sum" -o "$work/$archive.sha256sum"
printf '%s  %s\n' "$(awk 'NR==1 {print $1}' "$work/$archive.sha256sum")" "$work/$archive" | sha256sum --check --status
tar -xzf "$work/$archive" -C "$work" "linux-$arch/helm"
helm="$work/linux-$arch/helm"
version=$("$helm" list -n kube-system --filter '^cilium$' -o json |
  python3 -c 'import json,sys; release,=json.load(sys.stdin); print(release["chart"].removeprefix("cilium-"))')
"$helm" upgrade cilium cilium --repo https://helm.cilium.io/ --version "$version" \
  -n kube-system --reuse-values --set envoyConfig.enabled=true -f "$here/hubble-metrics.yaml" --wait --timeout 4m
/usr/local/bin/k3s kubectl -n kube-system rollout status daemonset/cilium --timeout=180s
/usr/local/bin/k3s kubectl -n kube-system get service hubble-metrics
