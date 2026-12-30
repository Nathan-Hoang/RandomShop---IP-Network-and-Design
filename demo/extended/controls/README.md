# RandomShop Cilium control checks

This directory contains two fixed-destination checks in `randomshop-controls`.
The inventory fixture uses a ClusterIP Service. The egress check opens TCP
connections to the two VM-local mock addresses on port 443. It sends no
application payload. Set up the extended shop first so both listeners exist.

From this directory on the VM, run `sudo bash verify.sh` to exercise both
stages and collect Hubble policy verdicts. The verifier restores the protected
settings on exit. The main manual recording notes are one directory up.

| Case | Baseline manifest | Protected manifest |
| --- | --- | --- |
| [T1046, Network Service Discovery](https://attack.mitre.org/techniques/T1046/) | `inventory-baseline.yaml` allows both designated clients. | `inventory-restricted.yaml` limits ingress to the inventory worker. |
| [T1048, Exfiltration Over Alternative Protocol](https://attack.mitre.org/techniques/T1048/) | `egress-baseline.yaml` permits both mock addresses. | `egress-restricted.yaml` permits the approved address on TCP 443. |

`probe.sh dev-probe inventory` and `probe.sh inventory-worker inventory`
test the two inventory clients. `probe.sh egress-probe approved` and
`probe.sh egress-probe alternate` test the outbound connections.
