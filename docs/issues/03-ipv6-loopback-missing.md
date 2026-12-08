# netbackend: lo has no ::1, so binding [::1] fails with EADDRNOTAVAIL

## Summary

On Linux, `lo` carries `::1/128` once it is up, in every network namespace. In gvx, `lo` has `127.0.0.1/8` but no `::1`, both in the sandbox's own network namespace and in namespaces created inside it, although the network stack has IPv6. Binding `[::1]` therefore fails with `EADDRNOTAVAIL`. Istio's ztunnel exits at startup because its admin server binds `[::1]:15000` ("admin server starts: Cannot assign requested address").

## Environment

- Output of `rungvx version`: `rungvx v0.36.10002026113000`, commit `e23d2463326d203f7205d9e81643f394bc591f64` (2026-12-07), go1.27.4 linux/amd64
- Host OS and version: Ubuntu 24.04.5 LTS, Linux 6.18
- Host CPU architecture: `amd64`
- Execution backend: `systrap`

## Minimal Reproduction

```sh
rungvx run --host-ca-certs -v "$PWD:/repro:ro" alpine:3.20 sh /repro/ipv6-loopback.sh
```

```sh
#!/bin/sh
# Does lo carry ::1, in the sandbox's own network namespace and in a new one
# (as a CNI plugin makes for a pod)? Run as root. Needs iproute2, util-linux
# (unshare) and python3.
if [ "$1" != check ]; then
  if command -v apk >/dev/null; then apk add -q iproute2 util-linux python3 >/dev/null || exit 1; fi
  echo "== this network namespace"; sh "$0" check
  echo "== a new network namespace"; unshare -n sh "$0" check
  exit
fi
ip link set lo up
echo "  lo IPv6 addresses: $(ip -6 -o addr show dev lo | awk '{print $4}' | tr '\n' ' ')"
echo "  route to ::1:      $(ip -6 route get ::1 2>&1 | head -1)"
python3 -c '
import socket
s = socket.socket(socket.AF_INET6)
try:
    s.bind(("::1", 15000)); s.listen(1); print("  bind [::1]:15000:  ok")
except OSError as e:
    print("  bind [::1]:15000:  FAILED: %s" % e)'
```

## Diagnostics

gvx v0.36:

```
== this network namespace
  lo IPv6 addresses: 
  route to ::1:      RTNETLINK answers: Network unreachable
  bind [::1]:15000:  FAILED: [Errno 99] Address not available
== a new network namespace
  lo IPv6 addresses: 
  route to ::1:      RTNETLINK answers: Network unreachable
  bind [::1]:15000:  FAILED: [Errno 99] Address not available
```

gvx v0.36 with the patch below:

```
== this network namespace
  lo IPv6 addresses: ::1/128 
  route to ::1:      ::1 dev lo src ::1 metric 0 
  bind [::1]:15000:  ok
== a new network namespace
  lo IPv6 addresses: ::1/128 
  route to ::1:      ::1 dev lo src ::1 metric 0 
  bind [::1]:15000:  ok
```

The Linux control couldn't run on this host, whose kernel has IPv6 disabled. On a Linux host with IPv6, `addrconf` adds `::1/128` to `lo` when it comes up, in every namespace, which is what the patched output shows.

**Cause.** `pkg/netbackend/nat_forwarder.go` `configureLoopbackNIC` adds only `127.0.0.1/8`. Both the sandbox's root stack (`NewLoopbackStack`, the NAT stack) and new network namespaces (`guestNetnsCreator`) get their loopback NIC from it.

**Proposed fix.** The attached `0003-fix-netbackend-give-lo-the-IPv6-loopback-address-1.patch` applies with `git am` after `0001` and `0002`, on v0.36.10002026113000. Wherever `127.0.0.1/8` is added, it adds `::1/128` and its route through the loopback NIC, when the stack has IPv6. This covers the namespace stack, the root NAT stack, the restored stack, and the packet-link and WireGuard route tables. `TestLoopbackHasIPv6Loopback` covers the namespace and root stacks and fails without the change.
