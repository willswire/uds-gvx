# netstack: `IP_TRANSPARENT` and `IPV6_TRANSPARENT` are accepted and ignored

### Description

`setsockopt(IP_TRANSPARENT, 1)` succeeds but does nothing, for any user:

- `getsockopt(IP_TRANSPARENT)` and `getsockopt(IPV6_TRANSPARENT)` fail with `ENOPROTOOPT`.
- `bind()` to an address that the stack doesn't own still fails with `EADDRNOTAVAIL`. Linux allows it for a transparent socket (`inet_bind()` with `inet->transparent`).
- An unprivileged process can set it. Linux requires `CAP_NET_RAW` or `CAP_NET_ADMIN` to turn it on, and returns `EPERM` otherwise.

Istio's ambient mode depends on it. In every pod, ztunnel opens a transparent socket, binds it to the address of the original client on another host and connects to the application, so that the application sees the client's address. In gVisor that bind fails, so no inbound connection reaches the application.

Making the option work also uncovers a routing bug. A packet from a socket not bound to a NIC, sent to a local address, goes through the loopback NIC (`findLocalRouteRLocked`). The loopback NIC accepts it only because the route adds the source address to it (`loopbackLocalRoute`), and the source is normally the destination. With a transparent source, the destination isn't on the loopback NIC, so the packet is dropped as `InvalidDestinationAddressesReceived`.

#### Linux vs gVisor

Linux 6.18:

```
TCP getsockopt IP_TRANSPARENT                  0
TCP bind 10.77.0.9                             EADDRNOTAVAIL
TCP setsockopt IP_TRANSPARENT 1                ok
TCP getsockopt IP_TRANSPARENT                  1
TCP bind 10.77.0.9                             ok
UDP setsockopt IP_TRANSPARENT 1                ok
UDP bind 10.77.0.9:15008                       ok
UDP send to 10.0.0.1:8080                      2
UDP source the server sees                     10.77.0.9:15008
TCP accepted from a transparent listener       1
TCPv6 socket                                   EAFNOSUPPORT
uid 65534 setsockopt IP_TRANSPARENT 1          EPERM
uid 65534 setsockopt IP_TRANSPARENT 0          ok
```

gVisor (`31bd1e7`):

```
TCP getsockopt IP_TRANSPARENT                  ENOPROTOOPT
TCP bind 10.77.0.9                             EADDRNOTAVAIL
TCP setsockopt IP_TRANSPARENT 1                ok
TCP getsockopt IP_TRANSPARENT                  ENOPROTOOPT
TCP bind 10.77.0.9                             EADDRNOTAVAIL
UDP setsockopt IP_TRANSPARENT 1                ok
UDP bind 10.77.0.9:15008                       EADDRNOTAVAIL
UDP send to 10.0.0.1:8080                      2
UDP source the server sees                     10.0.0.1:63155
TCP accepted from a transparent listener       ENOPROTOOPT
TCPv6 setsockopt IPV6_TRANSPARENT 1            ok
TCPv6 getsockopt IPV6_TRANSPARENT              ENOPROTOOPT
TCPv6 setsockopt IPV6_TRANSPARENT, 1 byte      ok
uid 65534 setsockopt IP_TRANSPARENT 1          ok
uid 65534 setsockopt IP_TRANSPARENT 0          ok
```

gVisor with the fix below:

```
TCP getsockopt IP_TRANSPARENT                  0
TCP bind 10.77.0.9                             EADDRNOTAVAIL
TCP setsockopt IP_TRANSPARENT 1                ok
TCP getsockopt IP_TRANSPARENT                  1
TCP bind 10.77.0.9                             ok
UDP setsockopt IP_TRANSPARENT 1                ok
UDP bind 10.77.0.9:15008                       ok
UDP send to 10.0.0.1:8080                      2
UDP source the server sees                     10.77.0.9:15008
TCP accepted from a transparent listener       1
TCPv6 setsockopt IPV6_TRANSPARENT 1            ok
TCPv6 getsockopt IPV6_TRANSPARENT              1
TCPv6 setsockopt IPV6_TRANSPARENT, 1 byte      EINVAL
uid 65534 setsockopt IP_TRANSPARENT 1          EPERM
uid 65534 setsockopt IP_TRANSPARENT 0          ok
```

This host's kernel has IPv6 disabled, so the `TCPv6` lines have no Linux control. The patched lines follow `do_ipv6_setsockopt()`, which reads an `int` for `IPV6_TRANSPARENT`.

#### Cause

`pkg/sentry/socket/netstack/netstack.go` lists `IP_TRANSPARENT` and `IPV6_TRANSPARENT` among the options it accepts and ignores, and the TCP and UDP bind paths (`tcp.Endpoint.bindLocked`, `network.Endpoint.BindAndThen`) accept only local addresses.

#### Suggested fix

I have a patch with tests and can open a pull request:

- A transparent flag in `SocketOptions`, which both options set and get. Turning it on needs `CAP_NET_RAW` or `CAP_NET_ADMIN` in the user namespace of the network namespace. `IP_TRANSPARENT` takes an `int` or a `char`, `IPV6_TRANSPARENT` an `int`.
- TCP and UDP bind accept a non-local address when the flag is set, and a socket that a transparent listener accepts is transparent, as on Linux.
- In `findLocalRouteRLocked`, a packet whose source isn't its destination goes through the NIC that owns the destination, which accepts it.

The tests are in `pkg/tcpip/tests/integration/loopback_test.go`: `TestTransparentSocketBindsNonLocalAddress` (TCP and UDP), `TestTransparentListenerPassesTransparencyOn` and `TestTransparentSocketSendsFromNonLocalAddress`, which fails without the routing change.

### Steps to reproduce

1. Save the script below as `ip-transparent.py`, and the two runners from the end of this section.
2. Run it in gVisor and, as a control, on Linux, as root:
   ```sh
   unshare -n ./run-in-runsc.sh /path/to/runsc python3 -I ./ip-transparent.py
   unshare -n ./run-on-linux.sh python3 -I ./ip-transparent.py
   ```

`ip-transparent.py`:

```python
# IP_TRANSPARENT: get and set, the capability check, and a transparent socket
# that binds to the address of another host and sends to a local socket. Run
# as root in a network namespace where an interface has 10.0.0.1/24.
import errno, os, socket, sys

IP_TRANSPARENT = 19
IPV6_TRANSPARENT = 75

def show(label, f):
    try:
        print("%-46s %s" % (label, f()))
    except OSError as e:
        print("%-46s %s" % (label, errno.errorcode.get(e.errno, e)))

s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
show("TCP getsockopt IP_TRANSPARENT", lambda: s.getsockopt(socket.SOL_IP, IP_TRANSPARENT))
show("TCP bind 10.77.0.9", lambda: s.bind(("10.77.0.9", 0)) or "ok")
show("TCP setsockopt IP_TRANSPARENT 1", lambda: s.setsockopt(socket.SOL_IP, IP_TRANSPARENT, 1) or "ok")
show("TCP getsockopt IP_TRANSPARENT", lambda: s.getsockopt(socket.SOL_IP, IP_TRANSPARENT))
show("TCP bind 10.77.0.9", lambda: s.bind(("10.77.0.9", 0)) or "ok")

server = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
server.bind(("10.0.0.1", 8080)); server.settimeout(5)
u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
show("UDP setsockopt IP_TRANSPARENT 1", lambda: u.setsockopt(socket.SOL_IP, IP_TRANSPARENT, 1) or "ok")
show("UDP bind 10.77.0.9:15008", lambda: u.bind(("10.77.0.9", 15008)) or "ok")
show("UDP send to 10.0.0.1:8080", lambda: u.sendto(b"hi", ("10.0.0.1", 8080)))
show("UDP source the server sees", lambda: "%s:%d" % server.recvfrom(16)[1])

l = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
l.setsockopt(socket.SOL_IP, IP_TRANSPARENT, 1)
l.bind(("10.0.0.1", 8081)); l.listen(1)
c = socket.create_connection(("10.0.0.1", 8081), timeout=5)
show("TCP accepted from a transparent listener", lambda: l.accept()[0].getsockopt(socket.SOL_IP, IP_TRANSPARENT))

try:
    s6 = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
except OSError as e:
    print("%-46s %s" % ("TCPv6 socket", errno.errorcode.get(e.errno, e)))
else:
    show("TCPv6 setsockopt IPV6_TRANSPARENT 1", lambda: s6.setsockopt(socket.IPPROTO_IPV6, IPV6_TRANSPARENT, 1) or "ok")
    show("TCPv6 getsockopt IPV6_TRANSPARENT", lambda: s6.getsockopt(socket.IPPROTO_IPV6, IPV6_TRANSPARENT))
    show("TCPv6 setsockopt IPV6_TRANSPARENT, 1 byte", lambda: s6.setsockopt(socket.IPPROTO_IPV6, IPV6_TRANSPARENT, b"\x01") or "ok")

sys.stdout.flush()
pid = os.fork()
if pid == 0:
    os.setgid(65534); os.setuid(65534)
    n = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    show("uid 65534 setsockopt IP_TRANSPARENT 1", lambda: n.setsockopt(socket.SOL_IP, IP_TRANSPARENT, 1) or "ok")
    show("uid 65534 setsockopt IP_TRANSPARENT 0", lambda: n.setsockopt(socket.SOL_IP, IP_TRANSPARENT, 0) or "ok")
    sys.stdout.flush()
    os._exit(0)
os.waitpid(pid, 0)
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

Still present on `master` at `f18b604f6` (2026-12-19): the code is unchanged there, the fix applies to it, and `TestTransparentSocketBindsNonLocalAddress`, `TestTransparentListenerPassesTransparencyOn` and `TestTransparentSocketSendsFromNonLocalAddress` fail to build without the change, since the option is new (run with `go test` on the `go` branch at `8bdcedc`, which matches `f18b604f6`).

### runsc debug logs (if available)

Not needed: the repro output shows the behavior.
