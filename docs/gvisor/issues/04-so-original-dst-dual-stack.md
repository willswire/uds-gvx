# tcp: `SO_ORIGINAL_DST` fails with `ENOENT` on dual-stack sockets

### Description

`getsockopt(SOL_IP, SO_ORIGINAL_DST)` on a TCP connection that a dual-stack listener (`[::]`) accepted from an IPv4 client fails with `ENOENT`. On an IPv4 listener it works. On Linux both work.

Istio's ztunnel listens on `[::]:15001` for the connections that `nat OUTPUT` redirects to it in ambient mode, and reads `SO_ORIGINAL_DST` to learn where they were going. In gVisor every outbound connection from an ambient pod fails. ztunnel's log:

```
failed to read SO_ORIGINAL_DST: Os { code: 2, kind: NotFound, ... }
connection failed src.addr=10.42.0.19:57308 dst.addr=127.0.0.1:15001 direction="outbound" error="attempted recursive call to ourselves"
```

#### Linux vs gVisor

Linux 6.18:

```
IPv4 listener 0.0.0.0:15001      SO_ORIGINAL_DST = 10.43.0.1:443
dual-stack listener [::]:15001   [Errno 97] Address family not supported by protocol
```

gVisor (`31bd1e7`):

```
IPv4 listener 0.0.0.0:15001      SO_ORIGINAL_DST = 10.43.0.1:443
dual-stack listener [::]:15001   SO_ORIGINAL_DST FAILED: [Errno 2] No such file or directory
```

gVisor with the fix below:

```
IPv4 listener 0.0.0.0:15001      SO_ORIGINAL_DST = 10.43.0.1:443
dual-stack listener [::]:15001   SO_ORIGINAL_DST = 10.43.0.1:443
```

This host's kernel has IPv6 disabled, so the Linux control only has the IPv4 listener. On Linux, a v4-mapped TCP socket's `SOL_IP` options go through `ipv6_getsockopt` to `ip_getsockopt` and `getorigdst`, which looks the connection up with its IPv4 addresses, and Istio ambient runs this way on Linux.

#### Cause

An IPv4 connection accepted on a dual-stack listener keeps the listener's `NetProto` (IPv6), while its endpoint ID holds IPv4 addresses and conntrack tracks it as IPv4. `Endpoint.GetSockOpt(*tcpip.OriginalDestinationOption)` in `pkg/tcpip/transport/tcp/endpoint.go` looks the connection up with `e.NetProto`, finds nothing and returns `ErrNoSuchFile`.

#### Suggested fix

I have a patch with a test and can open a pull request. It looks the connection up with the protocol the endpoint uses, `effectiveNetProtos[0]` when there is exactly one, as for an accepted endpoint. `TestRedirectedConnectionOriginalDst` in `pkg/tcpip/tests/integration/iptables_test.go` has an IPv4 and a dual-stack case; the dual-stack case fails without the change.

### Steps to reproduce

1. Save the script below as `so-original-dst.sh`, and the two runners from the end of this section.
2. Run it in gVisor and, as a control, on Linux, as root:
   ```sh
   unshare -n ./run-in-runsc.sh /path/to/runsc sh ./so-original-dst.sh
   unshare -n ./run-on-linux.sh sh ./so-original-dst.sh
   ```

`so-original-dst.sh`:

```sh
#!/bin/sh
# nat OUTPUT REDIRECTs a connection to a listener, which asks SOL_IP
# SO_ORIGINAL_DST where it was going, as Istio's ztunnel does on its
# dual-stack listener [::]:15001. Needs iptables-legacy and python3, and a
# default route.
iptables-legacy -t nat -A OUTPUT -p tcp -d 10.43.0.1 --dport 443 -j REDIRECT --to-ports 15001
python3 -I - <<'PY'
import socket, struct
SO_ORIGINAL_DST = 80
for name, fam in (("IPv4 listener 0.0.0.0:15001", socket.AF_INET), ("dual-stack listener [::]:15001", socket.AF_INET6)):
    try:
        l = socket.socket(fam)
    except OSError as e:
        print("%-32s %s" % (name, e)); continue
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

The scripts run the same way on gVisor and on Linux: the program under test sees `10.0.0.1/24` with a default route via `10.0.0.2`, which is the network namespace outside it. `run-in-runsc.sh` uses `runsc do`; `run-on-linux.sh` builds the same layout with a nested network namespace as the Linux control. `PEER_CMD`, if set, runs at `10.0.0.2`.

`run-in-runsc.sh`:

```sh
#!/bin/sh
# Runs CMD in runsc's netstack at 10.0.0.1/24; the network namespace outside
# the sandbox is 10.0.0.2, where PEER_CMD, if set, runs in the background.
# `runsc do` needs a default route to set its network up; --net-raw lets
# iptables work in the sandbox.
# Usage: unshare -n run-in-runsc.sh RUNSC CMD...
runsc=$1; shift
ip link set lo up
ip link add h0 type veth peer name h1
ip addr add 172.31.0.1/24 dev h0
ip link set h0 up; ip link set h1 up
ip route add default via 172.31.0.2 dev h0
[ -n "$PEER_CMD" ] && { sh -c "$PEER_CMD" </dev/null >/dev/null 2>&1 & peer=$!; }
"$runsc" --root="${TMPDIR:-/tmp}/runsc-root" --network=sandbox --net-raw --ignore-cgroups do -ip 10.0.0.1 -quiet "$@"
[ -n "$peer" ] && kill $peer
```

`run-on-linux.sh`:

```sh
#!/bin/sh
# Runs CMD on Linux in a network namespace at 10.0.0.1/24, the same layout as
# run-in-runsc.sh: the namespace outside is 10.0.0.2, where PEER_CMD, if set,
# runs in the background.
# Usage: unshare -n run-on-linux.sh CMD...
ip link set lo up
ip link add h0 type veth peer name h1
ip addr add 10.0.0.2/24 dev h0; ip link set h0 up
unshare -n sleep 600 & ns=$!; sleep 0.2
ip link set h1 netns $ns
[ -n "$PEER_CMD" ] && { sh -c "$PEER_CMD" </dev/null >/dev/null 2>&1 & peer=$!; }
nsenter -t $ns -n sh -c 'ip link set lo up; ip addr add 10.0.0.1/24 dev h1; ip link set h1 up; ip route add default via 10.0.0.2; "$@"' sh "$@"
kill $ns $peer
```

### runsc version

```shell
runsc version VERSION_MISSING
spec: 1.2.1
```

Built from source with `go build ./runsc`, with the sidecar binaries in `gvisor-bin/` next to it (`gvisor_sentry` from `./runsc/cmd/sentry`; the freestanding ones with the compiler flags of their `BUILD` rules).

### docker version (if using docker)

Not used: the repro runs with `runsc do`, platform `systrap`.

### uname

`Linux 6.18 x86_64` (Ubuntu 24.04.5 LTS)

### kubectl (if using Kubernetes)

Not needed for the repro. We found this running k3s v1.37 with Istio ambient (UDS Core 1.18) in [gvx](https://github.com/gfire-sigs/gvx), which embeds the gVisor Sentry and carries the same code: v0.36 then, and still v0.41.10052026121400.

### repo state (if built from source)

The repro outputs above are from the `go` branch at `31bd1e7` (2026-12-07), whose sources match `master` at `1935177`.

Still present on `master` at `f18b604f6` (2026-12-19): the code is unchanged there, the fix applies to it, and `TestRedirectedConnectionOriginalDst` fails without the change (run with `go test` on the `go` branch at `8bdcedc`, which matches `f18b604f6`).

### runsc debug logs (if available)

Not needed: the repro output shows the behavior.
