# netlink: binding NETLINK_ROUTE to several multicast groups fails with EOPNOTSUPP (FRR zebra, MetalLB frr-k8s)

## Summary

A `NETLINK_ROUTE` socket should be able to bind to any combination of the `rtnetlink` multicast groups, as on Linux. In gvx, binding to the groups that FRR's `zebra` asks for (`0x800404e0`) fails with `EOPNOTSUPP`. Only `RTMGRP_IPV4_ROUTE` and `RTMGRP_IPV6_ROUTE` among them are accepted. zebra exits with `Can't bind netlink-listen (NS 0) socket to group 0x800404e0: Not supported`, so MetalLB's default `frr-k8s` mode can't run. MetalLB in L2 mode with `frrk8s.enabled: false` works.

## Environment

- Output of `rungvx version`: `rungvx v0.36.10002026113000`, commit `e23d2463326d203f7205d9e81643f394bc591f64` (2026-12-07), go1.27.4 linux/amd64
- Host OS and version: Ubuntu 24.04.5 LTS, Linux 6.18
- Host CPU architecture: `amd64`
- Execution backend: `systrap`

## Minimal Reproduction

```sh
# gvx
rungvx run --host-ca-certs -v "$PWD:/repro:ro" alpine:3.20 sh /repro/netlink-groups.sh

# Linux control
unshare -n sh ./netlink-groups.sh
```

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

## Diagnostics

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

gvx v0.36:

```
bind groups 0x800404e0 (zebra)           FAILED: [Errno 95] Not supported
bind 0x20 RTMGRP_IPV4_MROUTE             FAILED: [Errno 95] Not supported
bind 0x40 RTMGRP_IPV4_ROUTE              ok
bind 0x80 RTMGRP_IPV4_RULE               FAILED: [Errno 95] Not supported
bind 0x400 RTMGRP_IPV6_ROUTE             ok
bind 0x40000 group 19 (RTNLGRP_IPV6_RULE) FAILED: [Errno 95] Not supported
bind 0x80000000 group 32 (RTNLGRP_NEXTHOP) FAILED: [Errno 95] Not supported
```

One option is to accept the bind for every group and deliver nothing on the groups gvx doesn't publish yet, as a Linux kernel without the matching feature does. We haven't checked whether zebra then works, or whether it needs notifications on those groups. No patch is attached for this one.
