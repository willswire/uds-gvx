# gvx issues and patches

Problems we found running k3s and UDS Core in [gvx](https://github.com/gfire-sigs/gvx) whose cause is in gvx's own code, not in the code it shares with gVisor. Those are in [`../gvisor/`](../gvisor/README.md).

Each issue is written to the [gvx issue templates](https://github.com/gfire-sigs/gvx/tree/main/.github/ISSUE_TEMPLATE). The first heading is the title; the rest is the body. An issue and its fix share a number and a name: `issues/NN-name.md` goes with `patches/NN-name.patch`.

| # | Issue | Template | Patch |
|---|---|---|---|
| 01 | [netstack: routes of type `local` are not supported](issues/01-local-routes.md) | Bug report | [`01-local-routes.patch`](patches/01-local-routes.patch) |
| 02 | [netbackend: lo has no ::1, so binding [::1] fails with EADDRNOTAVAIL](issues/02-ipv6-loopback-missing.md) | Bug report | [`02-ipv6-loopback-missing.patch`](patches/02-ipv6-loopback-missing.patch) |
| 03 | [Populate a new named volume from the image, as Docker does](issues/03-named-volume-not-populated-from-image.md) | Feature request | none |
| 04 | [k3s's SQLite datastore stalls under load in gvx](issues/04-k3s-sqlite-stalls-under-load.md) | Bug report | none |

Istio ambient needs 01 and 02 here, and [gVisor 01 to 04](../gvisor/README.md) once they reach gvx. With all six fixes, ported to gvx, UDS Core 1.18 Slim Dev (`core-base` and `core-identity-authorization`) deploys unmodified on uds-gvx. uds-gvx works around 03 with the `data/cni` links and 04 by running k3s on embedded etcd.

## Status

As of 2026-12-19, none are filed, and gvx v0.41.10052026121400 has none of them. The patches here are still against v0.36 and don't apply to v0.41 as they are: gvx's sync of gVisor made `tcpip.Address` an alias of `netip.Addr`, and `nat_forwarder.go` has changed. [`build/gvx-ambient`](../../build/gvx-ambient/README.md) has 01 and 02 ported to v0.41, combined with gVisor fixes. Rebase these onto gvx `main` before filing.

## Applying the patches

They are a `git format-patch` series against gvx v0.36.10002026113000 (commit `e23d2463`). Each applies alone; together they apply in order:

```sh
git -C gvx checkout -b uds-gvx-fixes e23d2463
git -C gvx am /path/to/uds-gvx/docs/gvx/patches/*.patch
./scripts/repro-build.sh /path/to/rungvx ./cmd/rungvx   # in gvx
```

New code is in `_xplat.go` files where possible, per gvx's tiering; the changes to files shared with gVisor are small hooks.

The commits are authored as `Claude <noreply@anthropic.com>`. Before you send them, review them and make them yours:

```sh
git -C gvx rebase e23d2463 --exec 'git commit --amend --no-edit --reset-author'
```

## Testing

- Each patch adds tests that fail without it. With both applied, `rungvx` builds and the tests of `pkg/tcpip/stack`, `pkg/sentry/socket/netstack`, `pkg/sentry/socket/netfilter`, `pkg/tcpip/network/...` and `pkg/netbackend` pass, except as below.
- The WireGuard tests in `pkg/netbackend` fail on this host with or without the patches ("peer has no listen_port"), so only its other tests were run.
- The repros in 01 and 02 were run on stock and patched `rungvx` (`systrap`), and 01 also on Linux 6.18 as a control. This host's kernel has IPv6 disabled, so 02 has no Linux control.
- One case of local routes depends on gVisor 03 and is left out of 01's tests: a socket that sets `SO_MARK` itself and is bound to a local address. Istio doesn't use it. 01 explains why.
