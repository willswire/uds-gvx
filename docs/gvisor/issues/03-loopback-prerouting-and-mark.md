# netstack: packets through `lo` skip `PREROUTING` and lose their mark

### Description

On Linux, a packet that the host sends to itself goes out through `lo` and comes back up the stack like any received packet. It traverses `raw` and `mangle PREROUTING`, and it keeps its mark (`loopback_xmit()` leaves `skb->mark` alone). In gVisor, such packets skip `PREROUTING`, and the loopback link endpoint drops the mark.

Istio's ambient mode depends on both. `istio-cni` marks the connections that ztunnel makes to the application in every pod with:

```
-t mangle -A PREROUTING -m mark --mark 0x539/0xfff -j CONNMARK --set-xmark 0x111/0xfff
```

ztunnel's socket has `SO_MARK 0x539` and its packets reach the application through `lo`, so in gVisor the rule never sees them and the application's replies don't get the mark that returns them to ztunnel.

#### Linux vs gVisor

Each `DROP` rule shows whether `mangle PREROUTING` sees the connection's packets on `lo`, with or without the client's mark:

Linux 6.18:

```
no rules                                                             connected
mangle PREROUTING -i lo -j DROP                                      BLOCKED
mangle PREROUTING -i lo -m mark --mark 0x539 -j DROP, mark 0x539     BLOCKED
mangle PREROUTING -i lo -m mark --mark 0x539 -j DROP, no mark        connected
```

gVisor (`31bd1e7`):

```
no rules                                                             connected
mangle PREROUTING -i lo -j DROP                                      connected
mangle PREROUTING -i lo -m mark --mark 0x539 -j DROP, mark 0x539     connected
mangle PREROUTING -i lo -m mark --mark 0x539 -j DROP, no mark        connected
```

gVisor with the fix below:

```
no rules                                                             connected
mangle PREROUTING -i lo -j DROP                                      BLOCKED
mangle PREROUTING -i lo -m mark --mark 0x539 -j DROP, mark 0x539     BLOCKED
mangle PREROUTING -i lo -m mark --mark 0x539 -j DROP, no mark        connected
```

#### Cause

- `pkg/tcpip/network/ipv4/ipv4.go` and `ipv6.go`, `HandlePacket`: "Loopback traffic skips the prerouting chain." `handleLocalPacket`, which delivers a packet whose destination `OUTPUT` rewrote to a local address, skips it too.
- `pkg/tcpip/link/loopback/loopback.go` builds the packet it delivers without copying `pkt.Mark`.

#### Suggested fix

I have a patch with tests and can open a pull request:

- The loopback link endpoint copies the mark.
- IPv4 and IPv6 run the `raw` and `mangle` `PREROUTING` chains on packets that loop back, through the loopback NIC or `handleLocalPacket`.
- Such a packet keeps the connection that `OUTPUT` tracked for it, as a looped skb keeps its conntrack entry. The connection is looked up again if the packet let go of it, but never created: a new entry for a packet that `OUTPUT` DNATed would track it as a second connection, and its reply would miss the reverse NAT. `nat` already ran in `OUTPUT`, so it doesn't run again.

`TestLoopbackPacketsTraversePrerouting` (IPv4 and IPv6) fails without the change. `TestLoopedPacketKeepsItsConnection` passes with or without it, and fails if `PREROUTING` runs on looped packets with the usual connection tracking and NAT.

### Steps to reproduce

1. Save the script below as `loopback-prerouting.sh`, and the two runners from the end of this section.
2. Run it in gVisor and, as a control, on Linux, as root:
   ```sh
   unshare -n ./run-in-runsc.sh /path/to/runsc sh ./loopback-prerouting.sh
   unshare -n ./run-on-linux.sh sh ./loopback-prerouting.sh
   ```

`loopback-prerouting.sh`:

```sh
#!/bin/sh
# Does mangle PREROUTING see a connection over lo, and the client's SO_MARK?
# Each rule drops what it sees; Istio ambient marks ztunnel's connections to a
# pod with such a rule. Needs iptables-legacy and python3.
IPT=iptables-legacy
conn() {
	python3 -I - "$1" <<'PY'
import socket, sys
SO_MARK = 36
l = socket.socket(); l.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
l.bind(("127.0.0.1", 9000)); l.listen(1)
c = socket.socket(); c.settimeout(2)
c.setsockopt(socket.SOL_SOCKET, SO_MARK, int(sys.argv[1], 0))
try:
    c.connect(("127.0.0.1", 9000)); print("connected")
except OSError:
    print("BLOCKED")
PY
}
t() { label=$1; mark=$2; shift 2; $IPT -t mangle -F; "$@"; printf '%-68s %s\n' "$label" "$(conn $mark)"; }

t "no rules"                                                      0x539 true
t "mangle PREROUTING -i lo -j DROP"                               0     $IPT -t mangle -A PREROUTING -i lo -j DROP
t "mangle PREROUTING -i lo -m mark --mark 0x539 -j DROP, mark 0x539" 0x539 $IPT -t mangle -A PREROUTING -i lo -m mark --mark 0x539 -j DROP
t "mangle PREROUTING -i lo -m mark --mark 0x539 -j DROP, no mark" 0     $IPT -t mangle -A PREROUTING -i lo -m mark --mark 0x539 -j DROP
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

Still present on `master` at `f18b604f6` (2026-12-19): the code is unchanged there, the fix applies to it, and `TestLoopbackPacketsTraversePrerouting` fails without the change (run with `go test` on the `go` branch at `8bdcedc`, which matches `f18b604f6`).

### runsc debug logs (if available)

Not needed: the repro output shows the behavior.
