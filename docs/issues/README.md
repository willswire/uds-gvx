# gvx issues to file upstream

Issues found while running k3s and UDS Core in gvx, written to the [gvx issue templates](https://github.com/gfire-sigs/gvx/tree/main/.github/ISSUE_TEMPLATE). In each file, the first heading is the issue title and the rest is the body. Where an issue offers a fix, attach the matching patch from [`../patches/`](../patches/).

| # | Issue | Template | Patch | Also in upstream gVisor |
|---|---|---|---|---|
| 01 | [`-m owner` drops packets in POSTROUTING; `--socket-exists` ignored](01-owner-match-postrouting.md) | Bug report | `0001` | yes |
| 02 | [Istio ambient's inbound path needs local routes and IP_TRANSPARENT](02-local-routes-and-transparent-sockets.md) | Bug report | `0002` | partly (IP_TRANSPARENT, loopback PREROUTING) |
| 03 | [`lo` has no `::1`](03-ipv6-loopback-missing.md) | Bug report | `0003` | no (gvx's `netbackend`) |
| 04 | [SO_ORIGINAL_DST fails on dual-stack sockets](04-so-original-dst-dual-stack.md) | Bug report | `0004` | yes |
| 05 | [Populate a new named volume from the image](05-named-volume-not-populated-from-image.md) | Feature request | none | no |
| 06 | [NETLINK_ROUTE multicast groups (FRR zebra)](06-netlink-route-multicast-groups.md) | Bug report | none | not checked |
| 07 | [k3s's SQLite datastore stalls under load](07-k3s-sqlite-stalls-under-load.md) | Bug report | none | not checked |

Issues 01–04 are what Istio ambient needs. With all four patches, UDS Core 1.18 Slim Dev (`core-base` and `core-identity-authorization`) deploys unmodified on uds-gvx. uds-gvx works around 05, 06 and 07 itself: the `data/cni` links, MetalLB without frr-k8s, and k3s on embedded etcd.

"Also in upstream gVisor" was checked against gVisor's `go` branch at `31bd1e7` (2026-12-07). Where it says yes, the same report may be worth filing with gVisor too.

## Testing

- The repro outputs were captured on Ubuntu 24.04 (Linux 6.18, `amd64`) with `rungvx` v0.36.10002026113000 (`systrap`), stock and patched. The Linux controls ran in a fresh network namespace.
- This host's kernel has IPv6 disabled, so 03 and 04 have no Linux control run. Those issues explain the Linux behavior instead.
