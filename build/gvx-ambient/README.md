# rungvx for Istio ambient

Istio ambient, UDS Core's default, needs five fixes that gvx v0.41 doesn't have yet. They are reported upstream from [`docs/gvisor/`](../../docs/gvisor/README.md) and [`docs/gvx/`](../../docs/gvx/README.md). Until they land, build `rungvx` from these three patches instead:

```sh
build/gvx-ambient/build-rungvx.sh ~/.local/bin/rungvx
```

The script fetches gvx v0.41.10052026121400 (`755c432b`), applies the patches, and builds with gvx's reproducible build script. On macOS it then signs the binary for Hypervisor.framework. It needs `git` and Go 1.21 or newer; the build downloads the Go version gvx pins.

Put the result on your `PATH` as `rungvx`. Or point the uds-gvx package's `GVX` variable at it: `--set-variables GVX=/path/to/rungvx` with `zarf`, or `GVX` under `uds-gvx` in a `uds-config.yaml` with `uds`.

| Patch | Fixes |
|---|---|
| `01-local-routes-and-transparent-sockets.patch` | gvx 01: local routes. gVisor 02 and 03: `IP_TRANSPARENT`, and `PREROUTING` and the mark through `lo` |
| `02-ipv6-loopback.patch` | gvx 02: `::1` on `lo` |
| `03-so-original-dst-dual-stack.patch` | gVisor 04: `SO_ORIGINAL_DST` on dual-stack sockets |

gVisor 01, the `owner` match in `POSTROUTING` and `--socket-exists`, needs no patch any more: it was fixed in gVisor ([#18353](https://github.com/google/gvisor/pull/18353)), and gvx has it since v0.41.10052026121400.

The patches combine fixes that `docs/` splits into gVisor and gvx issues, so they don't match the ones there one to one.

## Porting to v0.41

The patches were first made against v0.36.10002026113000. Moving them to v0.41 needed:

- **Conflicts:** gvx's own changes to `ipv4.go`, `ipv6.go`, `nic.go`, `transport/internal/network/endpoint.go` and `netbackend/nat_forwarder.go` were resolved by keeping upstream's code and adding the patches' behavior to it.
- **`netip`:** gVisor's sync made `tcpip.Address`, `tcpip.AddressWithPrefix` and `tcpip.Subnet` aliases of `netip.Addr` and `netip.Prefix`. The patches' code and tests now use the `netip` API.
- **An accept race in a test:** in `TestAmbientInboundReachesTheAppFromTheClientAddress`, the listener can queue the connection after the connect completes. The test now waits for it, as it already waited for the connect.

## Tested

- The tests of `pkg/sentry/socket/netfilter`, `pkg/sentry/socket/netstack`, `pkg/tcpip/stack`, `pkg/tcpip/network/ipv4`, `pkg/tcpip/network/ipv6`, `pkg/tcpip/transport/tcp`, `pkg/tcpip/transport/udp` and `pkg/netbackend` pass on macOS (`darwin/arm64`). `go vet` finds nothing new for `darwin` or `linux`.
- The script and the patched `rungvx` with UDS Core 1.18 Slim Dev, on an Apple Silicon Mac (`hvf`).
- The v0.36 patches were also deployed with UDS Core on Linux (`systrap`, `amd64`). The v0.41 patches have not been run on Linux yet.
