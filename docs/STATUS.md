# uds-gvx status

As of 2026-12-20. Branch `gvx-ambient` at `e6b7e23`.

## Summary

uds-gvx is a working spike. It runs a local UDS development cluster with no VM and no Docker: k3s (`v1.37.2-k3s1`, uds-k3d's image) runs inside a [gvx](https://github.com/gfire-sigs/gvx) sandbox. gvx is a gVisor derivative that runs Linux containers on macOS, Windows and Linux.

On Linux (`amd64`, gvx's `systrap` backend):

- The uds-k3d-equivalent cluster deploys with the released `rungvx` v0.36.
- UDS Core 1.18 Slim Dev (`core-base` and `core-identity-authorization`) deploys unmodified, including Istio ambient. It needs a patched `rungvx` until six fixes land upstream.

macOS (Apple Silicon, `hvf`) is the main reason the project exists, but nothing has run there yet.

## What works

| Milestone | Result | Notes |
|---|---|---|
| k3s node reaches `Ready` in gvx | Done | uds-k3d's glibc k3s image, legacy iptables, root filesystem on a named volume |
| `zarf init` | Done | |
| uds-k3d dev stack (MetalLB, NGINX, CoreDNS `*.uds.dev`, local-path, MinIO) | Done | Imported unchanged from uds-k3d v0.21.6, plus one MetalLB values overlay |
| UDS Core 1.18 Slim Dev with Istio ambient | Done, with patched `rungvx` | [`bundles/core-slim-dev`](../bundles/core-slim-dev/uds-bundle.yaml) and [`build/gvx-ambient`](../build/gvx-ambient/README.md) |
| macOS (Apple Silicon) | Not tried | Build script cross-compiles for `darwin/arm64`; signing and `hvf` untested |
| Windows | Not tried | The package's actions are POSIX shell; Windows needs PowerShell versions |

## Where it was tested

Everything ran on one Linux `amd64` host (Ubuntu 24.04, kernel 6.18) with no IPv6. Untested:

- the `arm64` flavor of the package and its bundled k3s images
- `hvf` on macOS, and signing `rungvx` for Hypervisor.framework
- `uds create` and `uds deploy` of the committed bundle file. The deploy that worked used the same bundle with local copies of the published packages.
- host ports 80 and 443 on macOS. If they can't be bound, set `HTTP_PORT` and `HTTPS_PORT` to 8080 and 8443.

## Workarounds in the package

Each was found by something breaking. They are in `start.sh`, which the `create-cluster` component writes, and in `values/`:

| Workaround | Why |
|---|---|
| `-rootfs-volume` | The default sandbox root is RAM-backed, so CNI plugins vanish on stop |
| `IPTABLES_MODE=legacy` | gvx has no nftables |
| `mount --make-rshared /` | No systemd; istio-cni needs a shared root mount |
| `--host-ca-certs` | Image pulls behind a TLS-inspecting proxy |
| Links into `data/cni` | `rungvx` doesn't populate a new named volume from the image (gvx issue 03) |
| k3s on embedded etcd (`--cluster-init`) | k3s's SQLite datastore stalls under load and k3s exits at its first compaction (gvx issue 04) |
| MetalLB without frr-k8s | Binding several `NETLINK_ROUTE` multicast groups fails (gVisor issue 05) |

## Upstream issues

Written up and ready for you to file; none are filed yet. Each issue and its patch share a number and a name. Problems in code gvx shares with gVisor are reported to gVisor only: gvx picks up the fixes when it syncs.

| Where | # | Issue | Patch | Ambient needs it |
|---|---|---|---|---|
| [gVisor](gvisor/README.md) | 01 | `-m owner` in `POSTROUTING`; `--socket-exists` lost | yes | yes |
| | 02 | `IP_TRANSPARENT` ignored | yes | yes |
| | 03 | Packets through `lo` skip `PREROUTING` and lose their mark | yes | yes |
| | 04 | `SO_ORIGINAL_DST` fails on dual-stack sockets | yes | yes |
| | 05 | `NETLINK_ROUTE` multicast groups (frr-k8s) | no | no |
| [gvx](gvx/README.md) | 01 | Routes of type `local` | yes | yes |
| | 02 | `lo` has no `::1` | yes | yes |
| | 03 | Populate a new named volume from the image (feature request) | no | no |
| | 04 | k3s's SQLite datastore stalls under load | no | no |

Before filing:

- Each patch adds tests that fail without it, and the repros show patched builds behaving like Linux.
- The patches are authored as Claude and carry no sign-off. Reset the author and sign off yourself, as the READMEs show; gVisor doesn't accept an AI sign-off.
- The gVisor patches were tested with `go test` only. Bazel was not run, so the `BUILD` change in gVisor 01 is unchecked.
- The IPv6 cases have no Linux control, because the test host has no IPv6.

## Patched `rungvx`

[`build/gvx-ambient`](../build/gvx-ambient/README.md) builds the `rungvx` that UDS Core was deployed with: gvx v0.36 plus four patches that combine the six ambient fixes above. They predate the split into gVisor and gvx issues, so they don't match `docs/` one to one. They lack the fix that lets a `--socket-exists` rule be listed and deleted correctly; Istio doesn't need it. Once the upstream fixes reach a gvx release, this directory goes away.

## Known gaps

- **Slow restarts.** After the node restarts, a new pod takes 50 to 90 seconds to run. Once, a pod failed with `StartError`. Not diagnosed.
- **No detached mode.** `rungvx run` stays in the foreground, so the package backgrounds the node. Nothing restarts it after a reboot.
- **SQLite stalls.** The cause in gvx is unknown; embedded etcd hides it.
- **Zarf schema.** A `v1alpha1` package with `yolo: true`, like uds-k3d. Zarf 1.0 warns that both are deprecated.
- **No delete command.** Deleting a cluster is four manual steps: stop the node, remove its two volumes, remove `~/.uds-gvx/NAME`, and remove its kubeconfig entries.

## Repository

[`willswire/uds-gvx`](https://github.com/willswire/uds-gvx):

- `main` has only the first commit. Use `gvx-ambient`, which adds embedded etcd, the `data/cni` links, the docs, the bundle and the patched build.
- `zarf.yaml` is the package; `upstream/uds-k3d` is the pinned uds-k3d submodule; `tests/validate.sh` checks a deployed cluster.

## Next steps

1. Run it on an Apple Silicon Mac: build the patched `rungvx`, then deploy the package and the bundle.
2. File the gVisor and gvx issues.
3. Merge `gvx-ambient` into `main`.
4. Diagnose the slow restarts and the SQLite stalls.
5. Drop `build/gvx-ambient` once a gvx release has the fixes.
