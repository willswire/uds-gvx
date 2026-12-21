# uds-gvx

A local UDS development cluster with no VM and no Docker. It is the
[uds-k3d](https://github.com/defenseunicorns/uds-k3d) package rebuilt on
[gvx](https://github.com/gfire-sigs/gvx): k3s runs in a gvx sandbox (a gVisor
derivative) instead of a k3d container. You need two CLIs, `zarf` and `rungvx`.

Status: spike. Tested on Linux (gvx systrap backend) only. macOS (hvf) and
Windows (whpx) are the reason this exists, but are untested.

## Use

```sh
git submodule update --init
zarf package create . --flavor arm64 --confirm
zarf package deploy zarf-package-uds-gvx-*.tar.zst --confirm
```

The deploy destroys any cluster of the same name, starts a new one, adds it to
your kubeconfig as `gvx-uds` and makes that the current context. Then it
installs the uds-k3d dev stack: MetalLB, NGINX on host ports 80 and 443,
CoreDNS rewrites for `*.uds.dev`, local-path RWX storage, MinIO.

| Task | Command |
| :--- | :--- |
| Stop | `rungvx stop -n uds` |
| Start again (after a stop or reboot) | `nohup sh ~/.uds-gvx/uds/start.sh > ~/.uds-gvx/uds/node.log 2>&1 &` |
| Destroy | Redeploy the package, or `rungvx stop -n uds && rungvx volume rm uds-root uds-rancher` |
| Validate | `tests/validate.sh` (needs `zarf` and `curl`) |

### UDS Core

[`bundles/core-slim-dev`](bundles/core-slim-dev/uds-bundle.yaml) is UDS
Core's own slim-dev bundle (1.18) with uds-k3d replaced by this package. Its
Istio ambient mode needs a patched `rungvx` for now; see
[`build/gvx-ambient`](build/gvx-ambient/README.md). You also need the `uds`
CLI. On an Apple Silicon Mac:

```sh
build/gvx-ambient/build-rungvx.sh ~/.local/bin/rungvx   # must come first on PATH
git submodule update --init
zarf package create . --flavor arm64 --confirm
uds create bundles/core-slim-dev -a arm64 --confirm
uds deploy bundles/core-slim-dev/uds-bundle-gvx-core-slim-dev-arm64-*.tar.zst --confirm \
  --set INGRESS_ADDR=0.0.0.0
```

macOS lets a non-root user bind ports below 1024 only on `0.0.0.0`, not on
`127.0.0.1`, so ingress on 80 and 443 needs `INGRESS_ADDR=0.0.0.0`. That
also exposes the gateways, Keycloak's admin console among them, on your LAN.
To keep them on loopback, use `--set HTTP_PORT=8080 --set HTTPS_PORT=8443`
instead and reach them at `https://...uds.dev:8443`.

On Linux `amd64`, use `--flavor amd64`, `-a amd64` and the bundle's
`0.0.1-amd64` ref.

Deploy-time variables (`uds deploy ... --set KEY=value`, or
`zarf package deploy ... --set-variables KEY=value`; `create` takes none of
them): `CLUSTER_NAME`, `GVX` (the rungvx
binary), `K3S_IMAGE`, `GVX_MEMORY`, `GVX_CPUS`, `API_PORT` (6550),
`INGRESS_ADDR` (127.0.0.1), `HTTP_PORT` (80), `HTTPS_PORT` (443),
`K3S_EXTRA_ARGS`. The dev stack's own
uds-k3d variables (`DOMAIN`, `COREDNS_OVERRIDES`, ...) work as they do there.

## Design

uds-gvx owns one thing: the cluster lifecycle. The `create-cluster` component
writes `~/.uds-gvx/NAME/start.sh`, the single place that knows how to run k3s
on gvx, and runs it. The dev stack is imported unchanged from uds-k3d (pinned
as the `upstream/uds-k3d` submodule) with one values overlay, so uds-k3d
fixes flow in by moving the pin.

The k3s system images ship inside the package (about 190 MB), so the node never
pulls them from Docker Hub.

## What gvx needs, and why

Each of these is in `start.sh`, and each was found by something breaking:

| Setting | Without it |
| :--- | :--- |
| `-rootfs-volume` | The sandbox root is RAM-backed. CNI plugins installed into `/bin` (istio-cni) vanish on stop, and every pod fails to start afterwards. |
| `-e IPTABLES_MODE=legacy` | gvx implements the legacy iptables interface, not nftables. |
| `mount --make-rshared /` | There is no systemd to do it, and istio-cni refuses to run without a shared root mount. |
| `--host-ca-certs` | Image pulls fail behind a TLS-inspecting proxy. |
| `data/cni` links | rungvx does not copy the image's `/var/lib/rancher/k3s/data/cni` into the new volume, as Docker does, so k3s uses `/bin` as its CNI directory and istio-cni, which UDS Core installs to `data/cni`, is never found. |
| `k3s server --cluster-init` | Under UDS Core's load, k3s's default SQLite datastore stalls for about 30 s a query in gvx, and its first compaction overruns a fixed 5 s timeout, which k3s treats as fatal. Embedded etcd avoids kine. The cause in gvx is still open. |
| `values/metallb-gvx.yaml` (`frrk8s.enabled: false`) | MetalLB's frr-k8s cannot bind the netlink multicast groups it needs on gvx. |

## Known gaps

- **Istio ambient (UDS Core's default) needs a patched gvx.** Ambient relies
  on six things gvx lacked; gvx v0.41 still lacks five. Four were in code gvx
  shares with gVisor, so they are reported there, with fixes, in
  [`docs/gvisor/`](docs/gvisor/README.md): the `owner` match in
  `POSTROUTING` (fixed in gVisor, and in gvx since v0.41.10052026121400),
  `IP_TRANSPARENT`, `PREROUTING` and the mark for packets through `lo`, and
  `SO_ORIGINAL_DST` on dual-stack sockets. Two are gvx's own, in
  [`docs/gvx/`](docs/gvx/README.md): routes of type `local`, and `::1` on
  `lo`. With the remaining five fixes,
  [`build/gvx-ambient`](build/gvx-ambient/README.md), UDS Core 1.18 Slim Dev
  deploys unmodified.
- **k3s runs on embedded etcd, not SQLite.** See the `--cluster-init` row
  above and [`docs/gvx/issues/04-k3s-sqlite-stalls-under-load.md`](docs/gvx/issues/04-k3s-sqlite-stalls-under-load.md).
- **Restarts are slow.** After a restart, a new pod takes 50 to 90 seconds to
  run. Once, in an earlier run, a new pod failed with `StartError`. Not
  diagnosed.
- **The node runs in the foreground.** `rungvx run` has no detached mode, so
  the package backgrounds `start.sh` itself. Nothing restarts the node after a
  reboot.
- **The actions are POSIX shell.** Windows needs PowerShell versions.
- **Zarf schema.** This is a `v1alpha1` package with `yolo: true`, like
  uds-k3d. Zarf 1.0 warns that both are deprecated.
