# rungvx for Istio ambient

Istio ambient, UDS Core's default, needs six fixes that gvx v0.36 doesn't have yet. They are reported upstream from [`docs/gvisor/`](../../docs/gvisor/README.md) and [`docs/gvx/`](../../docs/gvx/README.md). Until they land, build `rungvx` from these four patches instead:

```sh
build/gvx-ambient/build-rungvx.sh ~/.local/bin/rungvx
```

The script fetches gvx v0.36.10002026113000 (`e23d2463`), applies the patches, and builds with gvx's reproducible build script. On macOS it then signs the binary for Hypervisor.framework. It needs `git` and Go 1.21 or newer; the build downloads the Go version gvx pins (1.27.4).

Put the result on your `PATH` as `rungvx`. Or point the uds-gvx package's `GVX` variable at it: `--set-variables GVX=/path/to/rungvx` with `zarf`, or `GVX` under `uds-gvx` in a `uds-config.yaml` with `uds`.

| Patch | Fixes |
|---|---|
| `01-owner-match-postrouting.patch` | gVisor 01: the `owner` match in `POSTROUTING`, and `--socket-exists` |
| `02-local-routes-and-transparent-sockets.patch` | gvx 01: local routes. gVisor 02 and 03: `IP_TRANSPARENT`, and `PREROUTING` and the mark through `lo` |
| `03-ipv6-loopback.patch` | gvx 02: `::1` on `lo` |
| `04-so-original-dst-dual-stack.patch` | gVisor 04: `SO_ORIGINAL_DST` on dual-stack sockets |

These are the patches UDS Core 1.18 Slim Dev was deployed with end to end. They predate the split into gVisor and gvx fixes, so they don't match the ones in `docs/` one to one. They also lack one fix from gVisor 01: a rule with `--socket-exists` is listed by `iptables-save` as `[unsupported revision]` and can't be deleted by its spec. Istio doesn't need either.

## Tested

- The script, on Linux (`amd64`). It also cross-compiles for `darwin/arm64`.
- The patched `rungvx` with UDS Core 1.18 Slim Dev, on Linux (`systrap`, `amd64`).
- Not yet on macOS: signing, the `hvf` backend with UDS Core, or the `arm64` flavor.
