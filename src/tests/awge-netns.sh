#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Three routers, two point-to-point links over IPv6, one label swap per direction.
set -eu
umask 077
work=$(mktemp -d)
nodes=
cleanup() {
	for ns in $nodes; do ip netns del "$ns"; done
	rm -f "$work"/*.key "$work"/*.pub "$work"/test.conf
	rmdir "$work"
}
trap cleanup EXIT
trap 'exit 1' INT TERM

a=awge-a-$$
p=awge-p-$$
b=awge-b-$$
for ns in "$a" "$p" "$b"; do
	ip netns add "$ns"
	nodes="$ns $nodes"
	ip -n "$ns" link set lo up
	ip netns exec "$ns" sysctl -qw net.mpls.platform_labels=393217 net.mpls.conf.lo.input=1
done

link() {
	local left=$1 right=$2 n=$3 ns i j
	ip -n "$left" link add "net$n" type veth peer name "net$n" netns "$right"
	for i in 1 2; do
		awge genkey > "$work/$n-$i.key"
		awge pubkey < "$work/$n-$i.key" > "$work/$n-$i.pub"
	done
	for i in 1 2; do
		j=$((3 - i))
		if [ "$i" = 1 ]; then ns=$left; else ns=$right; fi
		ip -n "$ns" addr add "2001:db8:$n::$i/64" dev "net$n" nodad
		ip -n "$ns" link set "net$n" mtu 1500 up
		ip -n "$ns" link add "awge$n" type awge
		ip netns exec "$ns" awge set "awge$n" private-key "$work/$n-$i.key" \
			listen-port "5182$n" peer "$(cat "$work/$n-$j.pub")" \
			allowed-ips "10.0.$n.$j/32,fe80::$j/128" endpoint "[2001:db8:$n::$j]:5182$n"
		ip -n "$ns" addr add "10.0.$n.$i/30" dev "awge$n"
		ip -n "$ns" addr add "fe80::$i/64" dev "awge$n" nodad
		ip -n "$ns" link set "awge$n" up
		ip netns exec "$ns" sysctl -qw "net.mpls.conf.awge$n.input=1"
	done
}
link "$a" "$p" 1
link "$p" "$b" 2

# The kernel and the CLI must both reject a second peer without replacing the first.
if ip netns exec "$a" awge set awge1 peer "$(cat "$work/2-2.pub")"; then exit 1; fi
printf '[Peer]\nPublicKey = %s\n' "$(cat "$work/1-2.pub")" "$(cat "$work/2-2.pub")" > "$work/test.conf"
if ip netns exec "$a" awge setconf awge1 "$work/test.conf"; then exit 1; fi
test "$(ip netns exec "$a" awge show awge1 peers)" = "$(cat "$work/1-2.pub")"
ip netns exec "$a" ping -q -c 1 -W 3 10.0.1.2
ip netns exec "$a" ping -q -6 -c 1 -W 3 fe80::2%awge1

# A learns the new port only after authenticating a packet from P.
ip netns exec "$p" awge set awge1 listen-port 51831
ip netns exec "$p" ping -q -c 1 -W 3 10.0.1.1
ip netns exec "$a" awge show awge1 endpoints | grep -Fq '[2001:db8:1::2]:51831'

# Neither an empty nor a non-matching AllowedIPs list restricts traffic.
ip netns exec "$a" awge set awge1 peer "$(cat "$work/1-2.pub")" allowed-ips ""
ip netns exec "$p" awge set awge1 peer "$(cat "$work/1-1.pub")" allowed-ips 198.51.100.0/24,2001:db8:ffff::/64
ip netns exec "$a" ping -q -c 1 -W 3 10.0.1.2
ip netns exec "$a" ping -q -6 -c 1 -W 3 fe80::2%awge1

# Check delivery before the receiving host's protocol handlers take over.
python3 - "$a" "$p" <<'PYTHON'
import os
import socket
import sys

def packet_socket(ns):
    with open("/run/netns/" + ns, "rb") as netns:
        os.setns(netns.fileno(), os.CLONE_NEWNET)
    return socket.socket(socket.AF_PACKET, socket.SOCK_DGRAM)

tx, rx = map(packet_socket, sys.argv[1:])
rx.settimeout(3)
for proto, payload in ((0x00fa, b"\0"), (0x8848, b"\x00\x06\x41\x40MPLS"),
                       (0x88b5, b"\x45" + bytes(1399))):
    rx.bind(("awge1", proto))
    tx.sendto(payload, ("awge1", proto))
    data, addr = rx.recvfrom(2048)
    assert addr[1] == proto and data == payload, hex(proto)
PYTHON

ip -n "$a" addr add 192.0.2.1/32 dev lo
ip -n "$b" addr add 192.0.2.2/32 dev lo
ip -n "$a" addr add 2001:db8::1/128 dev lo nodad
ip -n "$b" addr add 2001:db8::2/128 dev lo nodad
# The swapped labels start with 0x45 and 0x60 on the wire, just like IP headers.
ip -n "$p" -f mpls route add 100 as 282624 via inet 10.0.2.2 dev awge2
ip -n "$p" -f mpls route add 400 as 393216 via inet 10.0.1.1 dev awge1
for label in 282624 300 301 302; do ip -n "$b" -f mpls route add "$label" dev lo; done
for label in 393216 600 601 602; do ip -n "$a" -f mpls route add "$label" dev lo; done

routes() {
	ip -n "$a" route replace 192.0.2.2/32 encap mpls "$1" via 10.0.1.2 dev awge1 src 192.0.2.1
	ip -n "$b" route replace 192.0.2.1/32 encap mpls "$2" via 10.0.2.1 dev awge2 src 192.0.2.2
	ip -n "$a" -6 route replace 2001:db8::2/128 encap mpls "$1" via fe80::2 dev awge1 src 2001:db8::1
	ip -n "$b" -6 route replace 2001:db8::1/128 encap mpls "$2" via fe80::1 dev awge2 src 2001:db8::2
	ip netns exec "$a" ping -q -M do -c 1 -W 3 -s 1372 192.0.2.2
	ip netns exec "$a" ping -q -6 -M do -c 1 -W 3 -s 1352 2001:db8::2
}
routes 100 400
routes 100/300 400/600
routes 100/300/301/302 400/600/601/602
if ip netns exec "$a" ping -q -M do -c 1 -W 1 -s 1373 192.0.2.2; then exit 1; fi

# A single syncconf may remove one peer and add its replacement.
printf '[Peer]\nPublicKey = %s\n' "$(cat "$work/2-2.pub")" > "$work/test.conf"
ip netns exec "$a" awge syncconf awge1 "$work/test.conf"
test "$(ip netns exec "$a" awge show awge1 peers)" = "$(cat "$work/2-2.pub")"
ip netns exec "$a" awge set awge1 peer "$(cat "$work/2-2.pub")" remove
test -z "$(ip netns exec "$a" awge show awge1 peers)"
echo 'AWGE L3 tests passed'
