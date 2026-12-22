# UDS gvx Environment

> [!IMPORTANT]
> This package should only be used for development and testing purposes. It is not intended for production use and all data is overwritten when the package is re-deployed.

This zarf package is [uds-k3d](https://github.com/defenseunicorns/uds-k3d) without Docker or a Linux VM: k3s runs in a [gvx](https://github.com/gfire-sigs/gvx) sandbox, a gVisor derivative, instead of a k3d container. gVisor's kernel runs in user space and nothing boots; gvx uses the host's hypervisor (Hypervisor.framework on macOS, KVM on Linux where available) only to isolate the sandbox. On top of k3s it installs uds-k3d's dev stack: MetalLB, NGINX on ports 80 and 443, CoreDNS rewrites for `*.uds.dev`, local-path RWX storage, and MinIO.

It is experimental. See [Compatibility](#compatibility).

## Compatibility

| Host | Status |
| :--- | :--- |
| Linux `amd64` | `rungvx` built, and the package deployed and validated, in CI on every pull request |
| Linux `arm64` | `rungvx` built in CI on every pull request; deploy untested (GitHub's arm64 runners have no KVM) |
| macOS on Apple Silicon (`arm64`, gvx's `hvf` backend) | `rungvx` built in CI on every pull request; deploy tested by hand, with UDS Core (GitHub's macOS runners have no Hypervisor.framework) |
| macOS on Intel | Untested |
| Windows | Not supported: the package's actions are POSIX shell |

The sandbox takes 4 CPUs and 12 GB of memory by default (`GVX_CPUS`, `GVX_MEMORY`). `GVX_CPUS` can't be more than the host has.

## Prerequisites

- [UDS CLI](https://uds.defenseunicorns.com/reference/cli/quickstart-and-usage/#install): version 0.27.0 or later
- `rungvx` with the fixes uds-gvx needs, until they are released upstream. Build it with `uds run build-rungvx` (needs Go). See [docs/RUNGVX.md](docs/RUNGVX.md).

## Deploy

To deploy the published package:

<!-- x-release-please-start-version -->

`uds zarf package deploy oci://ghcr.io/willswire/packages/uds-gvx:0.1.1 --confirm`

<!-- x-release-please-end -->

The deploy destroys any cluster of the same name, starts a new one, adds it to your kubeconfig as `gvx-uds`, and makes that the current context.

> [!NOTE]
> Like uds-k3d, ports 80 and 443 listen on all addresses, so the cluster's gateways are reachable from your network. To keep them on loopback, see [docs/PORTS.md](docs/PORTS.md).

## Create

This package is published via CI, but can be created and deployed locally with:

`uds run` (build, deploy, and validate), or `uds run build` and `uds run deploy`

Packages are per architecture: `uds run build --set ARCH=amd64` or `--set ARCH=arm64`.

## Remove

To delete your cluster run:

`rungvx stop -n uds && rungvx volume rm uds-root uds-rancher` (uds is the default cluster name)

Redeploying the package also replaces the cluster.

## Start and Stop

The node runs in the background, started by `~/.uds-gvx/uds/start.sh`. Nothing restarts it after a reboot.

```bash
# to stop the default UDS cluster
rungvx stop -n uds

# to start the default UDS cluster
nohup sh ~/.uds-gvx/uds/start.sh > ~/.uds-gvx/uds/node.log 2>&1 &
```

## UDS Core

UDS Core runs on uds-gvx, Istio ambient included. A bundle and a fast-boot checkpoint package for it are in progress on a [uds-core spike branch](https://github.com/willswire/uds-core).

## Additional Info

Deploy-time variables (`--set-variables KEY=value`): `CLUSTER_NAME` (uds), `GVX` (the rungvx binary), `K3S_IMAGE`, `GVX_MEMORY` (12g), `GVX_CPUS` (4), `API_PORT` (6550), `INGRESS_ADDR` (0.0.0.0), `HTTP_PORT` (80), `HTTPS_PORT` (443), `K3S_EXTRA_ARGS`. The dev stack's variables (`DOMAIN`, `ADMIN_DOMAIN`, `NGINX_EXTRA_PORTS`, `COREDNS_OVERRIDES`) work as in uds-k3d.

### Additional Details and Documentation

- [Ports and macOS](docs/PORTS.md)
- [rungvx: the patched build, and why](docs/RUNGVX.md)
- [uds-k3d's dev stack docs](https://github.com/defenseunicorns/uds-k3d/tree/main/docs), which apply here too
