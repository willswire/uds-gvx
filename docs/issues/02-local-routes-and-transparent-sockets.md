# netstack: Istio ambient's inbound path needs local routes and IP_TRANSPARENT

## Summary

With Istio in ambient mode, inbound traffic to a pod never reaches the app in gvx. On Linux, ztunnel connects to the app from the address of the remote client, and the app's reply returns to ztunnel through a `local` route selected by the connection's mark. gvx is missing several pieces of that path:

- `ip route add local ...` fails with "Not supported".
- `IP_TRANSPARENT` is accepted but ignored, so binding to a non-local address fails with `EADDRNOTAVAIL`.
- Packets looping through `lo` lose their mark and skip `PREROUTING`.

## Environment

- Output of `rungvx version`: `rungvx v0.36.10002026113000`, commit `e23d2463326d203f7205d9e81643f394bc591f64` (2026-12-07), go1.27.4 linux/amd64
- Host OS and version: Ubuntu 24.04.5 LTS, Linux 6.18
- Host CPU architecture: `amd64`
- Execution backend: `systrap`

## Minimal Reproduction

`ambient-inbound.sh` reproduces the in-pod inbound path without Istio. It uses the rules and constants `istio-cni` installs in every ambient pod (istio `cni/pkg/iptables/iptables.go`, `AppendInpodRules`, and `iptables_linux.go`):

```sh
# gvx
rungvx run --host-ca-certs -v "$PWD:/repro:ro" alpine:3.20 sh /repro/ambient-inbound.sh

# Linux control, in a throwaway network namespace
unshare -n -m sh -c 'mount --make-rprivate / && sh ./ambient-inbound.sh'
```

```sh
#!/bin/sh
# Istio ambient's in-pod inbound path, without Istio: does a transparent connection
# from a non-local source address work, with replies steered back by fwmark + a
# local route? Rules and constants are the ones istio-cni installs in every ambient pod
# (istio cni/pkg/iptables/iptables.go AppendInpodRules, iptables_linux.go).
#
#   ztunnel: socket(IP_TRANSPARENT, SO_MARK=0x539), bind(CLIENT_IP), connect(POD_IP:8080)
#   mangle PREROUTING: mark 0x539 -> connmark 0x111        (marks the connection)
#   mangle OUTPUT:     connmark 0x111 -> mark              (app's reply gets the mark)
#   ip rule fwmark 0x111 lookup 100; table 100: local 0.0.0.0/0 dev lo
#                                                           (reply to CLIENT_IP is delivered locally)
# Run as root in a fresh network namespace. Needs ip, iptables-legacy and python3.
if command -v apk >/dev/null; then apk add -q iproute2 iptables iptables-legacy python3 >/dev/null || exit 1; fi
POD_IP=10.99.0.2
CLIENT_IP=10.77.0.9

r() { printf '%-62s ' "$*"; out=$("$@" 2>&1) && echo ok || echo "FAILED: $out"; }

ip link set lo up
r ip link add v0 type veth peer name v1
r ip addr add $POD_IP/24 dev v0
ip link set v0 up; ip link set v1 up
# A pod has a default route via eth0. Linux routes the app's reply with it first, then
# reroutes when mangle OUTPUT restores the mark; without it the reply has no route at all.
r ip route replace default via 10.99.0.1 dev v0
r iptables-legacy -t mangle -A PREROUTING -m mark --mark 0x539/0xfff -j CONNMARK --set-xmark 0x111/0xfff
r iptables-legacy -t mangle -A OUTPUT -m connmark --mark 0x111/0xfff -j CONNMARK --restore-mark --nfmask 0xffffffff --ctmask 0xffffffff
r ip rule add fwmark 0x111/0xfff pref 32764 lookup 100
r ip route add local 0.0.0.0/0 dev lo table 100

cat > /tmp/ambient-inbound.py <<'EOF'
import socket, sys, threading
POD_IP, CLIENT_IP = sys.argv[1], sys.argv[2]
IP_TRANSPARENT, SO_MARK = 19, 36

app = socket.socket()
app.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
app.bind((POD_IP, 8080)); app.listen(1); app.settimeout(6)
def serve():
    try:
        c, peer = app.accept()
        c.sendall(("peer=%s" % peer[0]).encode()); c.close()
    except Exception as e:
        print("  app: %s" % e)
threading.Thread(target=serve, daemon=True).start()

z = socket.socket()
z.settimeout(5)
step = "setsockopt IP_TRANSPARENT"
try:
    z.setsockopt(socket.SOL_IP, IP_TRANSPARENT, 1)
    step = "setsockopt SO_MARK 0x539"; z.setsockopt(socket.SOL_SOCKET, SO_MARK, 0x539)
    step = "bind non-local %s" % CLIENT_IP; z.bind((CLIENT_IP, 0))
    step = "connect %s:8080 from %s" % (POD_IP, CLIENT_IP); z.connect((POD_IP, 8080))
    step = "receive reply"; got = z.recv(64).decode()
except Exception as e:
    print("transparent connect: FAILED at %s: %s" % (step, e)); sys.exit(1)
print("transparent connect: ok, app saw %s" % got)
EOF
printf '%-62s ' "== with the local route:"; echo
python3 /tmp/ambient-inbound.py $POD_IP $CLIENT_IP
ip route del local 0.0.0.0/0 dev lo table 100
printf '%-62s ' "== without it (the reply should not get back):"; echo
python3 /tmp/ambient-inbound.py $POD_IP $CLIENT_IP
```

## Diagnostics

Linux 6.18. With the patch below, gvx prints exactly the same:

```
ip link add v0 type veth peer name v1                          ok
ip addr add 10.99.0.2/24 dev v0                                ok
ip route replace default via 10.99.0.1 dev v0                  ok
iptables-legacy -t mangle -A PREROUTING -m mark --mark 0x539/0xfff -j CONNMARK --set-xmark 0x111/0xfff ok
iptables-legacy -t mangle -A OUTPUT -m connmark --mark 0x111/0xfff -j CONNMARK --restore-mark --nfmask 0xffffffff --ctmask 0xffffffff ok
ip rule add fwmark 0x111/0xfff pref 32764 lookup 100           ok
ip route add local 0.0.0.0/0 dev lo table 100                  ok
== with the local route:                                       
transparent connect: ok, app saw peer=10.77.0.9
== without it (the reply should not get back):                 
transparent connect: FAILED at connect 10.99.0.2:8080 from 10.77.0.9: timed out
```

gvx v0.36:

```
ip link add v0 type veth peer name v1                          ok
ip addr add 10.99.0.2/24 dev v0                                ok
ip route replace default via 10.99.0.1 dev v0                  ok
iptables-legacy -t mangle -A PREROUTING -m mark --mark 0x539/0xfff -j CONNMARK --set-xmark 0x111/0xfff ok
iptables-legacy -t mangle -A OUTPUT -m connmark --mark 0x111/0xfff -j CONNMARK --restore-mark --nfmask 0xffffffff --ctmask 0xffffffff ok
ip rule add fwmark 0x111/0xfff pref 32764 lookup 100           ok
ip route add local 0.0.0.0/0 dev lo table 100                  FAILED: RTNETLINK answers: Not supported
== with the local route:                                       
transparent connect: FAILED at bind non-local 10.77.0.9: [Errno 99] Address not available
RTNETLINK answers: No such process
== without it (the reply should not get back):                 
transparent connect: FAILED at bind non-local 10.77.0.9: [Errno 99] Address not available
```

**What the path needs, and where gvx differs from Linux:**

1. **Routes of type `local` (`RTN_LOCAL`).** netlink rejects them. Linux delivers a packet that matches one to the host, whatever its destination address.
2. **`IP_TRANSPARENT` / `IPV6_TRANSPARENT`.** `pkg/sentry/socket/netstack/netstack.go` lists both among the ignored options. Linux lets a transparent socket bind to a non-local address (`inet_bind()`), and enabling it needs `CAP_NET_RAW` or `CAP_NET_ADMIN`.
3. **The mark through `lo`.** `pkg/tcpip/link/loopback` builds a new packet without `pkt.Mark`. Linux's `loopback_xmit` keeps `skb->mark`. A packet whose mark changes in `OUTPUT` must also be routed again (`ip_route_me_harder`).
4. **`PREROUTING` for looped-back packets.** `ipv4.go` / `ipv6.go` skip the prerouting chain for loopback traffic ("Loopback traffic skips the prerouting chain."). On Linux, a packet through `lo` traverses `raw` and `mangle PREROUTING` with its existing conntrack entry, which is where the `CONNMARK --set-xmark` rule sees ztunnel's packet.
5. **The app's reply isn't pinned to `lo`.** Linux leaves the output interface of an unbound socket's reply unset (`inet_request_bound_dev_if`). The reply goes out by the routing table until its mark selects the local route back to ztunnel.

**Proposed fix.** The attached `0002-feat-netstack-local-routes-and-transparent-sockets-f.patch` applies with `git am` after `0001`, on v0.36.10002026113000. It implements the five points above, mostly in new `_xplat.go` files, with small hooks in the upstream files. Unit tests cover each point and fail without the change, including:

- `TestAmbientInboundReachesTheAppFromTheClientAddress` and `TestAmbientInboundNeedsTheLocalRoute`.
- `TestLoopedPacketKeepsItsConnection`: a looped packet after OUTPUT DNAT must reuse its conntrack entry, not be tracked again.

With this patch and `0003`/`0004`, UDS Core 1.18 (Istio ambient, Keycloak, authservice) deploys unmodified on k3s in gvx.

Points 2 and 4 are the same in upstream gVisor (`go` branch at `31bd1e7`).
