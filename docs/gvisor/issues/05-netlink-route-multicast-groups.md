# netlink: binding `NETLINK_ROUTE` to several multicast groups fails with `EOPNOTSUPP` (FRR zebra, MetalLB frr-k8s)

### Description

A `NETLINK_ROUTE` socket should be able to bind to any combination of the `rtnetlink` multicast groups, as on Linux. In gVisor, binding to the groups that FRR's `zebra` asks for (`0x800404e0`) fails with `EOPNOTSUPP`. Of those groups, only `RTMGRP_IPV4_ROUTE` and `RTMGRP_IPV6_ROUTE` are accepted.

zebra exits with `Can't bind netlink-listen (NS 0) socket to group 0x800404e0: Not supported`, so MetalLB's default `frr-k8s` mode can't run. MetalLB in L2 mode with `frrk8s.enabled: false` works.

#### Linux vs gVisor

Linux 6.18:

```
bind groups 0x800404e0 (zebra)           ok
bind 0x20 RTMGRP_IPV4_MROUTE             ok
bind 0x40 RTMGRP_IPV4_ROUTE              ok
bind 0x80 RTMGRP_IPV4_RULE               ok
bind 0x400 RTMGRP_IPV6_ROUTE             ok
bind 0x40000 group 19 (RTNLGRP_IPV6_RULE) ok
bind 0x80000000 group 32 (RTNLGRP_NEXTHOP) ok
```

gVisor (`31bd1e7`):

```
bind groups 0x800404e0 (zebra)           FAILED: [Errno 95] Operation not supported
bind 0x20 RTMGRP_IPV4_MROUTE             FAILED: [Errno 95] Operation not supported
bind 0x40 RTMGRP_IPV4_ROUTE              ok
bind 0x80 RTMGRP_IPV4_RULE               FAILED: [Errno 95] Operation not supported
bind 0x400 RTMGRP_IPV6_ROUTE             ok
bind 0x40000 group 19 (RTNLGRP_IPV6_RULE) FAILED: [Errno 95] Operation not supported
bind 0x80000000 group 32 (RTNLGRP_NEXTHOP) FAILED: [Errno 95] Operation not supported
```

#### Cause

`joinGroups` in `pkg/sentry/socket/netlink/socket.go` returns `ErrNotSupported` for any group outside `supportedGroups`: `RTNLGRP_LINK`, `RTNLGRP_IPV4_IFADDR`, `RTNLGRP_IPV4_ROUTE`, `RTNLGRP_IPV6_IFADDR` and `RTNLGRP_IPV6_ROUTE`.

#### Suggested fix

One option is to accept the bind for every group and deliver nothing on the groups gVisor doesn't publish yet, as a Linux kernel without the matching feature does. We haven't checked whether zebra then works, or whether it needs notifications on those groups. No patch for this one.

### Steps to reproduce

1. Save the script below as `netlink-groups.sh`, and the two runners from the end of this section.
2. Run it in gVisor and, as a control, on Linux, as root:
   ```sh
   unshare -n ./run-in-runsc.sh /path/to/runsc sh ./netlink-groups.sh
   unshare -n ./run-on-linux.sh sh ./netlink-groups.sh
   ```

`netlink-groups.sh`:

```sh
#!/bin/sh
# FRR's zebra binds its NETLINK_ROUTE listen socket to groups 0x800404e0.
# Which of those groups can a netlink socket join? Needs python3.
if command -v apk >/dev/null; then apk add -q python3 >/dev/null || exit 1; fi
python3 - <<'PY'
import socket
NAMES = {0x20: "RTMGRP_IPV4_MROUTE", 0x40: "RTMGRP_IPV4_ROUTE", 0x80: "RTMGRP_IPV4_RULE",
         0x400: "RTMGRP_IPV6_ROUTE", 0x40000: "group 19 (RTNLGRP_IPV6_RULE)",
         0x80000000: "group 32 (RTNLGRP_NEXTHOP)"}
def try_bind(groups):
    s = socket.socket(socket.AF_NETLINK, socket.SOCK_RAW, socket.NETLINK_ROUTE)
    try:
        s.bind((0, groups)); return "ok"
    except OSError as e:
        return "FAILED: %s" % e
    finally:
        s.close()
print("%-40s %s" % ("bind groups 0x800404e0 (zebra)", try_bind(0x800404e0)))
for bit in sorted(NAMES):
    print("%-40s %s" % ("bind 0x%x %s" % (bit, NAMES[bit]), try_bind(bit)))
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

Not needed for the repro. We found this running k3s v1.37 with Istio ambient (UDS Core 1.18) in [gvx](https://github.com/gfire-sigs/gvx) v0.36, which embeds the gVisor Sentry and carries the same code.

### repo state (if built from source)

`go` branch at `31bd1e7` (2026-12-07). Its sources are the same as `master` at `1935177`, where the fix below applies.

### runsc debug logs (if available)

Not needed: the repro output shows the behavior.
