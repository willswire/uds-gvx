# gvx patches

A series of four `git format-patch` patches against gvx v0.36.10002026113000 (commit `e23d2463`). Together they make Istio ambient, and so UDS Core, work in gvx. Each patch goes with an issue in [`../issues/`](../issues/).

| Patch | Fixes | Files |
|---|---|---|
| `0001-fix-netfilter-allow-the-owner-match-in-POSTROUTING-a.patch` | [01](../issues/01-owner-match-postrouting.md): the `owner` match in `POSTROUTING`, and `--socket-exists` | 5 |
| `0002-feat-netstack-local-routes-and-transparent-sockets-f.patch` | [02](../issues/02-local-routes-and-transparent-sockets.md): local routes, `IP_TRANSPARENT`, the mark and `PREROUTING` through `lo` | 26 |
| `0003-fix-netbackend-give-lo-the-IPv6-loopback-address-1.patch` | [03](../issues/03-ipv6-loopback-missing.md): `::1` on `lo` | 4 |
| `0004-fix-tcp-find-the-original-destination-of-IPv4-connec.patch` | [04](../issues/04-so-original-dst-dual-stack.md): `SO_ORIGINAL_DST` on dual-stack sockets | 2 |

Apply them in order:

```sh
git -C gvx checkout -b uds-gvx-patches e23d2463
git -C gvx am /path/to/uds-gvx/docs/patches/*.patch
```

Each patch adds unit tests that fail without it. At every step of the series, `rungvx` builds and the tests of the touched packages pass. Those packages are `pkg/sentry/socket/netfilter`, `pkg/sentry/socket/netstack`, `pkg/tcpip/stack`, `pkg/tcpip/link/loopback`, `pkg/tcpip/transport/tcp`, `pkg/tcpip/transport/udp` and `pkg/netbackend`. The WireGuard tests in `pkg/netbackend` fail on our host with or without the series ("peer has no listen_port"), so only its loopback tests were run per step.

To build `rungvx` from the patched tree:

```sh
./scripts/repro-build.sh /path/to/rungvx ./cmd/rungvx
```

New code is in `_xplat.go` files where possible, per gvx's tiering. The changes to upstream gVisor files are small hooks into them.

The commits are authored as `Claude <noreply@anthropic.com>`. To submit them under your own name, apply them and reset the author with `git rebase e23d2463 --exec 'git commit --amend --no-edit --reset-author'`.
