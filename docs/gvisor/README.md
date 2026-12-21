# gVisor issues and patches

Problems we found running k3s and UDS Core in gvx whose cause is in code gvx shares with upstream [gVisor](https://github.com/google/gvisor). They belong upstream: once gVisor fixes them, gvx picks the fixes up when it next syncs. So gvx gets no separate patch for them.

Each issue is written to gVisor's [bug report template](https://github.com/google/gvisor/blob/master/.github/ISSUE_TEMPLATE/bug_report.yml). The first heading is the title; the rest is the body. An issue and its fix share a number and a name: `issues/NN-name.md` goes with `patches/NN-name.patch`.

| # | Issue | Patch |
|---|---|---|
| 01 | [netfilter: `-m owner` drops packets in POSTROUTING, and `--socket-exists` is lost](issues/01-owner-match-postrouting.md) | [`01-owner-match-postrouting.patch`](patches/01-owner-match-postrouting.patch) |
| 02 | [netstack: `IP_TRANSPARENT` and `IPV6_TRANSPARENT` are accepted and ignored](issues/02-ip-transparent.md) | [`02-ip-transparent.patch`](patches/02-ip-transparent.patch) |
| 03 | [netstack: packets through `lo` skip `PREROUTING` and lose their mark](issues/03-loopback-prerouting-and-mark.md) | [`03-loopback-prerouting-and-mark.patch`](patches/03-loopback-prerouting-and-mark.patch) |
| 04 | [tcp: `SO_ORIGINAL_DST` fails with `ENOENT` on dual-stack sockets](issues/04-so-original-dst-dual-stack.md) | [`04-so-original-dst-dual-stack.patch`](patches/04-so-original-dst-dual-stack.patch) |
| 05 | [netlink: binding `NETLINK_ROUTE` to several multicast groups fails with `EOPNOTSUPP`](issues/05-netlink-route-multicast-groups.md) | none |

01 to 04 are what Istio ambient needs from gVisor. gvx also needs its own [01 and 02](../gvx/README.md). uds-gvx works around 05 by running MetalLB without frr-k8s.

## Status

As of 2026-12-19:

- **01 is fixed.** Filed as [google/gvisor#18288](https://github.com/gvisor/gvisor/issues/18288) and fixed by [#18353](https://github.com/gvisor/gvisor/pull/18353), merged 2026-12-10. gvx has the fix since v0.41.10052026121400, which syncs gVisor `release-20261214.0`. Its patch here is kept for the record only.
- **02, 03 and 04 are filed**, as [#18801](https://github.com/gvisor/gvisor/issues/18801), [#18802](https://github.com/gvisor/gvisor/issues/18802) and [#18803](https://github.com/gvisor/gvisor/issues/18803). Their fixes are open as [#18804](https://github.com/gvisor/gvisor/pull/18804), [#18805](https://github.com/gvisor/gvisor/pull/18805) and [#18806](https://github.com/gvisor/gvisor/pull/18806). Each applies alone to `master` at `f18b604f6`, and its new tests fail there without it. `build/gvx-ambient` carries them, ported to gvx v0.41.
- **05 is not filed, and partly fixed in gvx only.** gvx added `RTNLGRP_IPV4_RULE` and `RTNLGRP_IPV6_RULE` (gfire-sigs/gvx#501) and a silent `RTNLGRP_NOTIFY` (#490). zebra's mask still fails in gvx, on `RTNLGRP_IPV4_MROUTE` (6) and `RTNLGRP_NEXTHOP` (32). gVisor master accepts none of the four.

## Applying the patches

They are a `git format-patch` series against gVisor `master` at `1935177` (2026-12-07), and apply in order:

```sh
git -C gvisor checkout -b ambient-fixes 1935177
git -C gvisor am /path/to/uds-gvx/docs/gvisor/patches/*.patch
```

The commits are authored as `Claude <noreply@anthropic.com>` and carry no `Signed-off-by`: gVisor's contributing guide doesn't allow an AI tool to sign off. Before you send them, review them, then make them yours and sign them off:

```sh
git -C gvisor rebase 1935177 --exec 'git commit --amend --no-edit --reset-author --signoff'
```

## Testing

- Each patch adds tests that fail without it. The tests were run with `go test`, one commit at a time, against gVisor's `go` branch at `31bd1e7`, whose sources match `1935177`. Bazel was not run, so the `BUILD` changes in 01 are untested.
- `pkg/tcpip/network/ipv4` and `ipv6` panic on an IGMP reference leak with or without the patches. Their tests were run with the leak mode set to log instead.
- Each issue's repro was run on Linux 6.18 as a control, on `runsc` built from `31bd1e7`, and on `runsc` with the patches. The outputs are in the issues.
- `runsc` was built with `go build ./runsc`, with its sidecars (`gvisor_sentry`, `runsc-netgofer` and the others) built into a `gvisor-bin/` directory next to it.
- This host's kernel has IPv6 disabled, so the IPv6 cases have no Linux control. The issues explain what Linux does instead.
- Two things in gVisor that are not bugs here but affect anyone writing repros: it rejects the target-less rules that Ubuntu's `iptables` 1.8.10 writes ("jump ... not preceded by UserChainTarget"), and it keeps no rule counters. The repros use explicit targets and `DROP` rules.
