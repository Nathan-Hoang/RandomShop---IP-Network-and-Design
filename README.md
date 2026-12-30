# RandomShop · K3s and Cilium

RandomShop is a single-node lab for demonstrating Cilium L3/L4 segmentation, HTTP policy, DNS-aware egress, and Hubble observability. A Traefik ingress serves the nginx storefront. The Python API calls a local HTTPS payment mock and stores successful orders in Redis. The `dev` pod is a separate test workload.

## Install on a fresh Ubuntu VM

Use Ubuntu with systemd on x86-64 or ARM64. Allow outbound access to GitHub, the K3s and Helm download endpoints, the Cilium chart repository, and the public container registries. Allocate about 2 vCPU, 4 GB RAM, and 15 GB free disk. Use an isolated lab network and avoid overlaps with `10.42.0.0/16`, `10.43.0.0/16`, `198.18.42.0/29`, and `198.18.43.0/29`.

```bash
sudo apt-get update
sudo apt-get install -y ca-certificates curl git iproute2 openssl python3
git clone https://github.com/Nathan-Hoang/RandomShop---IP-Network-and-Design.git
cd RandomShop---IP-Network-and-Design
sudo bash install.sh
sudo bash verify.sh
sudo bash demo/extended/setup.sh
sudo bash demo/extended/verify.sh
```

The installer uses K3s `v1.36.5+k3s1`, Cilium chart `1.20.5`, and Helm `v3.19.0`. It configures Cilium to handle Kubernetes Service forwarding and enables the Envoy configuration API and Hubble metrics. It installs the payment mock and Hubble forwarding as systemd services, generates lab TLS material, and applies the manifests. The extended setup starts the second storefront and its observability stack. Each verifier creates a synthetic checkout. The extended verifier also exercises and resets the temporary demo controls. To install just the original storefront, stop after `sudo bash verify.sh`.

- **Storefront** at `http://<VM_IP>/` from a browser that can reach the VM. Get the node IP with `sudo k3s kubectl get nodes -o wide`.
- **Hubble UI** at `http://127.0.0.1:12000/` from a browser inside the VM. From your workstation, run `ssh -N -L 12000:127.0.0.1:12000 <VM_USER>@<VM_IP>` and open the same loopback URL locally.
- **Verifier** uses the node IP for the storefront. Override it with `sudo env SHOP_URL=http://<VM_IP> bash verify.sh` if your network setup uses another route.

## Reproduce the staged policy demo

Run these steps in the cloned repository on the VM. Open Hubble and show a successful storefront checkout before changing policies.

1. **Baseline.** Run `sudo k3s kubectl delete -f policies.json --ignore-not-found`. From `dev`, check the API Service on TCP 8080 and Redis Service on TCP 6379. Both connections should succeed.
2. **Default deny.** Run `sudo k3s kubectl apply -f demo/policies/randomshop-default-deny.yaml`. Repeat the `dev` checks. DNS should resolve and TCP should time out.
3. **L3/L4.** Make a temporary copy of `demo/policies/api-access.yaml`. Remove `ingress[0].toPorts[0].rules` and the entire payment egress item containing `toFQDNs` and TCP 443. Apply the temporary copy, `web-access.yaml`, and `redis-access.yaml`. Open `http://<VM_IP>/admin` to see the mock operations data as JSON. `dev` remains isolated.
4. **L7.** Put the HTTP rules back in the temporary file and apply it again. Keep its name `api-access` and namespace `backend`. Reload `http://<VM_IP>/admin` to show the JSON error with HTTP 403. The storefront catalog remains available.
5. **Payment egress.** Run `sudo k3s kubectl apply -f demo/policies/api-access.yaml`. Checkout should return HTTP 201. Run `sudo bash verify.sh` to check the resulting policy set end to end.

For the HTTP comparison, run the following from the VM:

```bash
sudo k3s kubectl -n frontend exec deploy/web -- \
  wget -S -O /dev/null http://api.backend.svc.cluster.local.:8080/products
sudo k3s kubectl -n frontend exec deploy/web -- \
  wget -S -O /dev/null http://api.backend.svc.cluster.local.:8080/admin
```

During the demo, `sudo k3s kubectl apply -f policies.json` restores all four final policies in one step. `verify.sh` includes the DNS and TCP checks from `dev` and checks the approved and comparison payment paths through checkout and a direct connection test.

## Repository layout

| Files | Role |
| --- | --- |
| `install.sh`, `verify.sh` | Bootstrap and smoke test |
| `k3s-config.yaml`, `k3s-config.d/`, `cilium-values.yaml` | Single-node cluster, Cilium Service forwarding, IPAM, and Hubble configuration |
| `workloads.json`, `policies.json` | Kubernetes workloads and final Cilium policies |
| `index.html`, `nginx.conf`, `api.py` | Readable application sources. Update their embedded ConfigMap copies in `workloads.json` when editing them. |
| `payment.py`, `payment-net.sh`, `payment.service` | HTTPS payment mock and isolated Linux network namespace |
| `coredns-randomshop.yaml`, `hubble-forward.service` | Lab DNS records and local Hubble UI access |
| `demo/policies/` | Four individual YAML policy files for the manual demo |

The payment mock uses `198.18.42.2` for `payments.randomshop.test` and `198.18.42.3` for the comparison hostname. The installer generates TLS material on the VM. The project uses synthetic payments and local storage for a single-node demonstration.

## Five threat scenarios and recordings

[Set up the extended RandomShop demo](demo/extended/README.md) to test inventory ingress, outbound reachability, payment TLS verification, Cilium HTTP authorization, and a catalog quota. The extension has its own storefront and fixtures on the same K3s node, with Prometheus and Grafana for monitoring.

| Scenario | Recording |
| --- | --- |
| Network Service Discovery | [T1046.mp4](demo/videos/T1046.mp4) |
| Outbound channel containment | [T1048.mp4](demo/videos/T1048.mp4) |
| TLS defense against simulated DNS misdirection | [T1557.mp4](demo/videos/T1557.mp4) |
| Broken Function Level Authorization | [OWASP_API5_2023.mp4](demo/videos/OWASP_API5_2023.mp4) |
| Unrestricted Resource Consumption | [OWASP_API4_2023.mp4](demo/videos/OWASP_API4_2023.mp4) |
