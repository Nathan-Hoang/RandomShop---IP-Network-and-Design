#!/usr/bin/env bash
set -euo pipefail

name=randomshop-demo-pay
if ! ip netns list | awk '{print $1}' | grep -Fxq "$name"; then ip netns add "$name"; fi
if ! ip link show rsdemo-pay >/dev/null 2>&1; then
  ip link add rsdemo-pay type veth peer name pay-peer netns "$name"
fi
ip address replace 198.18.43.1/29 dev rsdemo-pay
ip link set rsdemo-pay up
ip -n "$name" link set lo up
ip -n "$name" address replace 198.18.43.2/29 dev pay-peer
ip -n "$name" address replace 198.18.43.3/29 dev pay-peer
ip -n "$name" link set pay-peer up
ip -n "$name" route replace default via 198.18.43.1
