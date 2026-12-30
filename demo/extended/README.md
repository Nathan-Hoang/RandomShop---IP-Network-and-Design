# RandomShop on K3s and Cilium

The extended shop uses `randomshop-demo`. The inventory and egress probes use
`randomshop-controls`. Cilium provides endpoint policy and runs the Envoy
listener for HTTP quota enforcement. Prometheus scrapes Cilium Envoy and Hubble,
and Grafana displays the measurements. The payment mock uses the separate
VM-local network `198.18.43.0/29`.

## Requirements and setup

Start with the [fresh VM installation in the main README](../../README.md).
The base installer configures Cilium Service forwarding, the Envoy Config API,
and Hubble metrics. The catalog quota uses Envoy's `envoy.filters.http.local_ratelimit`.

Run from the repository root on the lab VM:

```bash
sudo bash demo/extended/setup.sh
sudo bash demo/extended/verify.sh
```

| Lab component | URL |
| --- | --- |
| Original shop | `http://<VM_IP>/` |
| Extended shop | `http://<VM_IP>:30081/` |
| Hubble | `http://127.0.0.1:12000/` on the VM |
| Grafana | `http://127.0.0.1:13000/d/randomshop-lab/randomshop-security-demo` on the VM |

Find `<VM_IP>` with `sudo k3s kubectl get nodes -o wide`. From the workstation,
forward the VM loopback ports to open Hubble and Grafana locally:

```bash
ssh -N -L 12000:127.0.0.1:12000 -L 13000:127.0.0.1:13000 <VM_USER>@<VM_IP>
```

## Five demonstrations

| Case | Evidence |
| --- | --- |
| MITRE ATT&CK T1046, Network Service Discovery | Both probes reach the fixture under the baseline. Cilium then allows only the inventory worker. |
| MITRE ATT&CK T1048, Exfiltration Over Alternative Protocol | The egress probe can initially connect to both mock destinations on TCP 443. Cilium then permits only the approved address. The probe tests the outbound channel without sending content. |
| MITRE CAPEC-142, DNS Cache Poisoning, with ATT&CK T1557 context | Approved checkout returns 201. An independent TLS client rejects the alternate mock for the approved payment hostname. |
| OWASP API5:2023, Broken Function Level Authorization | Cilium Envoy applies HTTP rules scoped to Kubernetes service accounts. Storefront `/admin` returns 403 and operations `/admin` returns 200. |
| OWASP API4:2023, Unrestricted Resource Consumption | Cilium redirects the catalog Service into a dedicated Envoy listener. The listener returns 429 after its token bucket runs out. After refill it forwards requests again. |

The rate limit is local to the configured Envoy process on this single-node
lab. Use Grafana panel **Envoy local rate-limit rejections (last minute)**
to see the metric collected by Prometheus. The verifier restores both test
policies and removes the temporary catalog quota. For recording, follow
`RandomShop_Extended_Manual_Demo.txt`.
