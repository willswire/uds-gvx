# netstack: routes of type `local` are not supported

## Summary

`ip route add local ...` fails with "Not supported". On Linux, a route of type `local` (`RTN_LOCAL`) delivers a packet to the host whatever its destination address. In the main table it makes the host accept a whole prefix ("AnyIP"); in a table that a `fwmark` rule selects, it brings marked packets back to the host. Istio's ambient mode adds this to every pod:

```
ip rule add fwmark 0x111/0xfff pref 32764 lookup 100
ip route add local 0.0.0.0/0 dev lo table 100
```

ztunnel connects to the application from the address of the original client, on another host. The application's reply to that address gets the connection's mark in `mangle OUTPUT`, and the local route returns it to ztunnel. Without local routes the reply leaves the pod and no inbound connection completes.

## Environment

- Output of `rungvx version`: `rungvx v0.36.10002026113000`, commit `e23d2463326d203f7205d9e81643f394bc591f64` (2026-12-07), go1.27.4 linux/amd64
- Host OS and version: Ubuntu 24.04.5 LTS, Linux 6.18
- Host CPU architecture: `amd64`
- Execution backend: `systrap`

## Minimal Reproduction

`local-routes.sh` adds a local route for `10.88.0.0/16` and Istio's rule and table, then sends UDP datagrams to a socket on `0.0.0.0:9000`:

```sh
# gvx
rungvx run --host-ca-certs -v "$PWD:/repro:ro" alpine:3.20 sh /repro/local-routes.sh

# Linux control, in a throwaway network namespace
unshare -n sh ./local-routes.sh
```

```sh
#!/bin/sh
# Routes of type local: a prefix of addresses this host accepts ("AnyIP"),
# and Istio ambient's fwmark table that returns marked packets to the host.
# A UDP socket on 0.0.0.0:9000 waits for each datagram. Run as root in a
# fresh network namespace. Needs iproute2, iptables-legacy and python3.
if command -v apk >/dev/null; then apk add -q iproute2 iptables iptables-legacy python3 >/dev/null || exit 1; fi
r() { printf '%-58s ' "$*"; out=$("$@" 2>&1) && echo ok || echo "FAILED: $out"; }

ip link set lo up
ip link add v0 type veth peer name v1
ip addr add 10.0.0.2/24 dev v0; ip link set v0 up; ip link set v1 up
ip route replace default via 10.0.0.1 dev v0
r ip route add local 10.88.0.0/16 dev lo
r ip rule add fwmark 0x111/0xfff pref 32764 lookup 100
r ip route add local 0.0.0.0/0 dev lo table 100

send() {
	python3 - "$@" <<'PY'
import socket, sys
label, dst, src, mark = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4], 0)
l = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); l.bind(("0.0.0.0", 9000)); l.settimeout(1)
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
if mark: s.setsockopt(socket.SOL_SOCKET, 36, mark)  # SO_MARK
if src != "-": s.bind((src, 0))
try:
    s.sendto(b"ping", (dst, 9000)); l.recv(4); got = "delivered here"
except OSError as e:
    got = "not delivered (%s)" % (e.strerror or "timed out")
print("%-58s %s" % (label, got))
PY
}
send "to 10.88.0.9"                                10.88.0.9 -        0
send "to 10.88.0.9 from 10.0.0.2"                  10.88.0.9 10.0.0.2 0
send "to 10.77.0.9 with SO_MARK 0x111"             10.77.0.9 -        0x111
send "to 10.77.0.9 from 10.0.0.2, no mark"         10.77.0.9 10.0.0.2 0
r iptables-legacy -t mangle -A OUTPUT -d 10.77.0.9 -j MARK --set-mark 0x111
send "to 10.77.0.9 from 10.0.0.2, marked in OUTPUT" 10.77.0.9 10.0.0.2 0
```

## Diagnostics

Linux 6.18. With the patch below, gvx prints exactly the same:

```
ip route add local 10.88.0.0/16 dev lo                     ok
ip rule add fwmark 0x111/0xfff pref 32764 lookup 100       ok
ip route add local 0.0.0.0/0 dev lo table 100              ok
to 10.88.0.9                                               delivered here
to 10.88.0.9 from 10.0.0.2                                 delivered here
to 10.77.0.9 with SO_MARK 0x111                            delivered here
to 10.77.0.9 from 10.0.0.2, no mark                        not delivered (timed out)
iptables-legacy -t mangle -A OUTPUT -d 10.77.0.9 -j MARK --set-mark 0x111 ok
to 10.77.0.9 from 10.0.0.2, marked in OUTPUT               delivered here
```

gvx v0.36:

```
ip route add local 10.88.0.0/16 dev lo                     FAILED: RTNETLINK answers: Not supported
ip rule add fwmark 0x111/0xfff pref 32764 lookup 100       ok
ip route add local 0.0.0.0/0 dev lo table 100              FAILED: RTNETLINK answers: Not supported
to 10.88.0.9                                               not delivered (timed out)
to 10.88.0.9 from 10.0.0.2                                 not delivered (timed out)
to 10.77.0.9 with SO_MARK 0x111                            not delivered (timed out)
to 10.77.0.9 from 10.0.0.2, no mark                        not delivered (timed out)
iptables-legacy -t mangle -A OUTPUT -d 10.77.0.9 -j MARK --set-mark 0x111 ok
to 10.77.0.9 from 10.0.0.2, marked in OUTPUT               not delivered (timed out)
```

**What gvx needs, as Linux does:**

1. **netlink accepts `RTN_LOCAL`** with a device and no gateway (`fib_check_nh()` rejects a gateway for the host scope), and lists it back. `pkg/sentry/socket/netstack/route_xplat.go` `validateNewRoute` rejects it with `ErrNotSupported`.
2. **Output:** a lookup that selects a local route sends the packet through `lo`.
3. **Input:** a packet whose destination no NIC owns is for this host when its input lookup, with its mark, selects a local route (`ip_route_input_slow()` finding `RTN_LOCAL`).
4. **A mark set in `OUTPUT` routes the packet again** with the new mark, as `ip_route_me_harder()` does. That's how Istio's `CONNMARK --restore-mark` rule selects table 100 for the application's reply.
5. **The reply to a packet that came in on `lo` isn't pinned to `lo`.** Linux leaves the output interface of an unbound socket's reply unset (`inet_request_bound_dev_if`). The application's first reply goes out by the main table until its mark selects the local route.

**Proposed fix.** The attached `01-local-routes.patch` applies with `git am` on v0.36.10002026113000. It implements the five points, mostly in new `_xplat.go` files, with small hooks in `stack.go`, `ipv4.go` and `ipv6.go`. A stack without local routes answers the input check from a counter, without a lookup. Unit tests cover each point and fail without it:

- netlink: `TestNewRouteAcceptsLocalRoute`, `TestNewRouteRejectsLocalRouteWithoutDeviceOrWithGateway`.
- lookups: `TestLocalRouteLoopsMarkedReplyBack`, `TestLookupRouteReportsTheLocalRoute`.
- delivery: `TestLocalRouteDeliversToThisHost`, `TestMarkSetInOutputReroutesThePacket`, `TestReplyToLoopedPacketIsNotPinnedToLo`.

**What else Istio ambient needs.** The rest of ambient's inbound path is in code that gvx shares with upstream gVisor, so we reported it there: `IP_TRANSPARENT`, `PREROUTING` and the mark for packets through `lo`, the `owner` match in `POSTROUTING`, and `SO_ORIGINAL_DST` on dual-stack sockets. One case is left out of the repro and the tests because it depends on the mark surviving `lo`: a socket that sets `SO_MARK 0x111` itself *and* is bound to a local address. Its packet goes out through `lo` but arrives without the mark, so the input lookup misses table 100. Istio's own path, where `mangle OUTPUT` sets the mark, doesn't depend on it.
