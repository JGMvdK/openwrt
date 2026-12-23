# Runs inside the VM. Two simulated radios: phy0 is set up by OpenWrt, phy1 is the peer.
ok() { echo "PASS $1"; }; bad() { echo "FAIL $1"; }
check() { local n="$1"; shift; "$@" >/dev/null 2>&1 && ok "$n" || bad "$n"; }
n="ip netns exec peer"
ip netns add peer; $n sleep 1000 & sleep 1
iw phy phy1 set netns "$(ip netns pids peer | head -1)"
for r in 0 1; do uci set wireless.radio$r.country=US; done
uci batch <<U
set wireless.radio0.disabled=0
set wireless.radio0.band=5g
set wireless.radio0.channel=36
set wireless.radio0.htmode=HE80
set wireless.m=wifi-iface
set wireless.m.device=radio0
set wireless.m.mode=mesh
set wireless.m.mesh_id=testmesh
set wireless.m.encryption=sae
set wireless.m.key=testpassword123
set wireless.m.mesh_fwding=0
set wireless.m.network=hard
set wireless.m.ifname=mesh0
set wireless.a=wifi-iface
set wireless.a.device=radio0
set wireless.a.mode=ap
set wireless.a.ssid=testap
set wireless.a.encryption=sae-mixed
set wireless.a.key=testpassword123
set wireless.a.network=lan
set wireless.a.ifname=ap0
set network.bat0=interface
set network.bat0.proto=batadv
set network.hard=interface
set network.hard.proto=batadv_hardif
set network.hard.master=bat0
set network.hard.mtu=1536
set network.t=interface
set network.t.device=bat0.7
set network.t.proto=static
set network.t.ipaddr=10.99.7.1/24
commit
U
/etc/init.d/network reload; sleep 8
net() { printf 'network={\n%s\n}\n' "$1" >/tmp/c; $n wpa_supplicant -i "$2" -D nl80211 -c /tmp/c >/tmp/o 2>&1 & pid=$!; }
$n iw phy phy1 interface add sta0 type managed
client() { # name, expected result, settings
	net "ssid=\"testap\"
scan_freq=5180
$3" sta0
	r=no; for i in $(seq 14); do grep -q EVENT-CONNECTED /tmp/o && { r=yes; break; }; sleep 1; done
	kill $pid; sleep 3; [ $r = "$2" ] && ok "$1" || bad "$1"
}
client "WPA2 client connects" yes 'key_mgmt=WPA-PSK
psk="testpassword123"'
client "WPA3 client connects" yes 'key_mgmt=SAE
sae_password="testpassword123"
ieee80211w=2'
client "wrong password is refused" no 'key_mgmt=SAE
sae_password="wrongpassword9"
ieee80211w=2'
$n iw dev sta0 del
$n iw phy phy1 interface add mesh1 type mp; $n ip link set mesh1 mtu 1536
$n ip link add bat0 type batadv; $n ip link set mesh1 master bat0; $n ip link set bat0 up
$n ip link add link bat0 name bat0.7 type vlan id 7; $n ip addr add 10.99.7.2/24 dev bat0.7; $n ip link set bat0.7 up
net 'ssid="testmesh"
mode=5
frequency=5180
key_mgmt=SAE
sae_password="testpassword123"
ieee80211w=2
mesh_fwding=0' mesh1
for i in $(seq 40); do ping -c1 -W1 10.99.7.2 >/dev/null 2>&1 && break; done
check "encrypted mesh carries a VLAN" ping -c3 -W2 10.99.7.2
check "mesh carries full size frames" ping -c3 -s 1472 -W2 10.99.7.2
check "firewall ruleset is valid" fw4 check
for s in dnsmasq odhcpd rpcd uhttpd dropbear network; do check "$s runs" sh -c "/etc/init.d/$s status | grep -q running"; done
check "optional tools are installed" sh -c 'for t in curl pppoe-server igmpproxy etherwake ttyd tcpdump iperf3 htop; do command -v $t || exit 1; done'
check "WAN input is rejected" sh -c 'nft list chain inet fw4 input_wan | grep -q reject_from_wan'
dmesg | grep -E 'BUG:|Oops|Call Trace|WARNING: CPU|refcount_t' && bad "kernel log is clean" || ok "kernel log is clean"
logread | grep -E 'crash loop|segfault' && bad "no crashing services" || ok "no crashing services"
