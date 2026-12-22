#!/bin/sh
set -eu
if ! ip netns list | awk '{print $1}' | grep -qx randomshop-pay; then
 ip netns add randomshop-pay
fi
if ! ip link show rshop-pay-host >/dev/null 2>&1; then
 ip link add rshop-pay-host type veth peer name rshop-pay-peer netns randomshop-pay
fi
ip address replace 198.18.42.1/29 dev rshop-pay-host
ip link set rshop-pay-host up
ip -n randomshop-pay link set lo up
ip -n randomshop-pay address replace 198.18.42.2/29 dev rshop-pay-peer
ip -n randomshop-pay address replace 198.18.42.3/29 dev rshop-pay-peer
ip -n randomshop-pay link set rshop-pay-peer up
ip -n randomshop-pay route replace default via 198.18.42.1
