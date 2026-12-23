#!/bin/bash
# Boot an x86 image and test it. Run as root. usage: qemu-test.sh <image.gz> [expected kernel]
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd) w=$(mktemp -d)
cleanup() { [ ! -f "$w/pid" ] || kill "$(cat "$w/pid")"; ip netns del vmlan; ip link del vmtap; rm -rf "$w"; } 2>/dev/null
trap cleanup EXIT
gzip -dc "$1" >"$w/x.img" || [ -s "$w/x.img" ] || exit 1 # OpenWrt appends metadata gzip warns about
accel="-cpu max"; [ ! -w /dev/kvm ] || accel="-enable-kvm -cpu host"
# The LAN side lives in its own namespace: 192.168.1.1 can only ever be the VM.
ip netns add vmlan; ip tuntap add vmtap mode tap
qemu-system-x86_64 $accel -smp 2 -m 1024 -display none -daemonize -pidfile "$w/pid" \
	-drive "file=$w/x.img,format=raw,if=virtio" \
	-netdev tap,id=l,ifname=vmtap,script=no,downscript=no -device virtio-net-pci,netdev=l \
	-netdev user,id=w -device virtio-net-pci,netdev=w -serial "file:$w/serial" || exit 1
ip link set vmtap netns vmlan
lan() { ip netns exec vmlan "$@"; }
lan ip link set lo up; lan ip link set vmtap up; lan ip addr add 192.168.1.50/24 dev vmtap
lan ip route add default via 192.168.1.1
vm() { lan ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=3 root@192.168.1.1 "$@"; }
for _ in $(seq 90); do vm -n true 2>/dev/null && break; sleep 1; done
{
	k=$(vm -n uname -r) && [ "$k" = "${2:-$k}" ] && echo "PASS boots kernel $k" || echo "FAIL boots kernel ${2:-} (got '$k')"
	sleep 5
	lan curl -s -m 10 http://192.168.1.1/cgi-bin/luci/ | grep -q luci_username && echo "PASS LuCI over HTTP" || echo "FAIL LuCI over HTTP"
	lan curl -sk -m 10 https://192.168.1.1/cgi-bin/luci/ | grep -q luci_username && echo "PASS LuCI over HTTPS" || echo "FAIL LuCI over HTTPS"
	ip=$(lan python3 - <<'P'
import socket, struct
q = struct.pack('>6H', 1, 256, 1, 0, 0, 0) + b'\7example\3com\0' + struct.pack('>2H', 1, 1)
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.settimeout(8); s.sendto(q, ('192.168.1.1', 53))
print(socket.inet_ntoa(s.recv(512)[-4:]))
P
	)
	[ -n "$ip" ] && echo "PASS DNS" || echo "FAIL DNS"
	lan curl -s -m 10 -o /dev/null -H 'Host: example.com' "http://${ip:-0.0.0.0}/" && echo "PASS NAT to the internet" || echo "FAIL NAT to the internet"
	timeout 240 ip netns exec vmlan ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR root@192.168.1.1 'sh -s' <"$here/qemu-guest.sh" 2>/dev/null
	vm -n reboot; sleep 10
	for _ in $(seq 90); do vm -n true 2>/dev/null && break; sleep 1; done
	[ "$(vm -n uci get wireless.a.ssid)" = testap ] && echo "PASS settings survive a reboot" || echo "FAIL settings survive a reboot"
} | tee "$w/result"
pass=$(grep -c ^PASS "$w/result") fail=$(grep -c ^FAIL "$w/result")
echo "$pass passed, $fail failed"
# A guest script that died early must not count as success.
if [ "$fail" -gt 0 ] || [ "$pass" -lt 22 ]; then tail -60 "$w/serial"; exit 1; fi
