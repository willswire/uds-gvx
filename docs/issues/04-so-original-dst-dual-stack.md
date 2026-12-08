# tcp: SO_ORIGINAL_DST fails with ENOENT for IPv4 connections on a dual-stack socket

## Summary

When nat `OUTPUT` redirects an IPv4 connection to a dual-stack listener (`[::]:PORT`, `IPV6_V6ONLY=0`), `getsockopt(SOL_IP, SO_ORIGINAL_DST)` on the accepted socket should return the connection's original destination. In gvx it fails with `ENOENT`; the same call on an IPv4 listener works. Istio's ztunnel listens on `[::]:15001` for the outbound traffic that `istio-cni` redirects to it. It reads `SO_ORIGINAL_DST` to learn where the connection was going, and without the answer treats the connection as addressed to itself and drops it ("attempted recursive call to ourselves"). Every pod's outbound traffic then fails.

## Environment

- Output of `rungvx version`: `rungvx v0.36.10002026113000`, commit `e23d2463326d203f7205d9e81643f394bc591f64` (2026-12-07), go1.27.4 linux/amd64
- Host OS and version: Ubuntu 24.04.5 LTS, Linux 6.18
- Host CPU architecture: `amd64`
- Execution backend: `systrap`

## Minimal Reproduction

```sh
rungvx run --host-ca-certs -v "$PWD:/repro:ro" alpine:3.20 sh /repro/so-original-dst.sh
```

```sh
#!/bin/sh
# nat OUTPUT REDIRECTs an IPv4 connection to a listener; the listener asks
# SOL_IP SO_ORIGINAL_DST where it was going. Istio's ztunnel listens on a
# dual-stack socket, [::]:15001. Run as root in a fresh network namespace.
# Needs iproute2, iptables-legacy and python3.
if command -v apk >/dev/null; then apk add -q iproute2 iptables iptables-legacy python3 >/dev/null || exit 1; fi
ip link set lo up
ip link add v0 type veth peer name v1
ip addr add 10.99.0.2/24 dev v0
ip link set v0 up; ip link set v1 up
ip route replace default via 10.99.0.1 dev v0
iptables-legacy -t nat -A OUTPUT -p tcp -d 10.43.0.1 --dport 443 -j REDIRECT --to-ports 15001
python3 - <<'PY'
import socket, struct
SO_ORIGINAL_DST = 80
for name, fam in (("IPv4 listener 0.0.0.0:15001", socket.AF_INET), ("dual-stack listener [::]:15001", socket.AF_INET6)):
    l = socket.socket(fam)
    l.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    if fam == socket.AF_INET6:
        l.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
    l.bind(("::" if fam == socket.AF_INET6 else "0.0.0.0", 15001)); l.listen(1)
    c = socket.create_connection(("10.43.0.1", 443), timeout=5)
    a, peer = l.accept()
    try:
        raw = a.getsockopt(socket.SOL_IP, SO_ORIGINAL_DST, 16)
        port, ip = struct.unpack("!2xH4s8x", raw)
        print("%-32s SO_ORIGINAL_DST = %s:%d" % (name, socket.inet_ntoa(ip), port))
    except OSError as e:
        print("%-32s SO_ORIGINAL_DST FAILED: %s" % (name, e))
    a.close(); c.close(); l.close()
PY
```

## Diagnostics

gvx v0.36:

```
IPv4 listener 0.0.0.0:15001      SO_ORIGINAL_DST = 10.43.0.1:443
dual-stack listener [::]:15001   SO_ORIGINAL_DST FAILED: [Errno 2] No such file or directory
```

gvx v0.36 with the patch below:

```
IPv4 listener 0.0.0.0:15001      SO_ORIGINAL_DST = 10.43.0.1:443
dual-stack listener [::]:15001   SO_ORIGINAL_DST = 10.43.0.1:443
```

The Linux control couldn't run on this host, whose kernel has IPv6 disabled. On Linux, a v4-mapped TCP socket's `SOL_IP` options go through `ipv6_getsockopt` to `ip_getsockopt`, and from there to `getorigdst`, which looks the connection up with its IPv4 addresses. Istio ambient runs with this configuration on Linux, and ztunnel reads `SO_ORIGINAL_DST` on its dual-stack listener, as its log below shows.

ztunnel's log in a UDS Core cluster on gvx v0.36:

```
failed to read SO_ORIGINAL_DST: Os { code: 2, kind: NotFound, ... }
connection failed src.addr=10.42.0.19:57308 dst.addr=127.0.0.1:15001 direction="outbound" error="attempted recursive call to ourselves"
```

**Cause.** An IPv4 connection accepted on a dual-stack listener keeps the listener's `NetProto` (IPv6) in `createConnectingEndpoint`, while its endpoint ID holds the IPv4 addresses and conntrack tracks it as IPv4. `Endpoint.GetSockOpt(*tcpip.OriginalDestinationOption)` in `pkg/tcpip/transport/tcp/endpoint.go` looks the connection up with `e.NetProto`, finds nothing, and returns `ErrNoSuchFile`.

**Proposed fix.** The attached `0004-fix-tcp-find-the-original-destination-of-IPv4-connec.patch` applies with `git am` after `0001`–`0003`, on v0.36.10002026113000. It looks the connection up with the protocol the connection uses (`effectiveNetProtos[0]` when there is exactly one), a five-line change. `TestRedirectedConnectionOnADualStackListenerHasItsOriginalDst` fails without it.

The same code is in upstream gVisor (`go` branch at `31bd1e7`).
