# rungvx

uds-gvx runs k3s with `rungvx`, gvx's CLI. UDS Core's Istio ambient mode, and parts of the dev stack, need fixes that released gvx doesn't have yet. Until it does, build `rungvx` from the `uds-gvx` branch of [willswire/gvx](https://github.com/willswire/gvx):

```console
uds run build-rungvx
```

It fetches the pinned commit, builds with gvx's reproducible build script (which downloads the Go toolchain gvx pins), signs the binary for Hypervisor.framework on macOS, and installs it as `~/.local/bin/rungvx`. Put that first on your `PATH`, set `--set RUNGVX_PATH=...` to install elsewhere, or point the package at it with `--set-variables GVX=/path/to/rungvx`.

## The fixes, and where they stand upstream

The branch is gvx v0.42.10012026121400 plus five commits, one per fix, each as it stands in review upstream:

| Fix | Upstream |
| :--- | :--- |
| `IP_TRANSPARENT` sockets | gVisor [#18801](https://github.com/gvisor/gvisor/issues/18801), fix in [#18804](https://github.com/gvisor/gvisor/pull/18804) |
| `PREROUTING` and the packet mark for traffic through `lo` | gVisor [#18802](https://github.com/gvisor/gvisor/issues/18802), fix in [#18805](https://github.com/gvisor/gvisor/pull/18805) |
| `SO_ORIGINAL_DST` on dual-stack sockets | gVisor [#18803](https://github.com/gvisor/gvisor/issues/18803), fix in [#18806](https://github.com/gvisor/gvisor/pull/18806) |
| Routes of type `local` | gvx [#565](https://github.com/gfire-sigs/gvx/issues/565), fix in [#567](https://github.com/gfire-sigs/gvx/pull/567) |
| `::1` on `lo` | gvx [#566](https://github.com/gfire-sigs/gvx/issues/566), fix in [#568](https://github.com/gfire-sigs/gvx/pull/568) |

The `owner` match in `POSTROUTING` ([#18288](https://github.com/gvisor/gvisor/issues/18288)) was fixed in gVisor by [#18353](https://github.com/gvisor/gvisor/pull/18353) and is in gvx since v0.41.10052026121400.

## Worked around in the package

These need no patch; `zarf.yaml` works around them:

| Problem | Workaround |
| :--- | :--- |
| The sandbox root is RAM-backed, so CNI plugins installed into `/bin` (istio-cni) vanish on restart | `-rootfs-volume` |
| gvx implements the legacy iptables interface, not nftables | `IPTABLES_MODE=legacy` |
| No systemd to make `/` a shared mount, which istio-cni requires | `mount --make-rshared /` |
| rungvx doesn't copy the image's `/var/lib/rancher/k3s/data/cni` into a new volume, as Docker does | The start script recreates the links |
| k3s's default SQLite datastore stalls under UDS Core's load, and its first compaction overruns a fixed 5 s timeout | `k3s server --cluster-init` (embedded etcd) |
| MetalLB's frr-k8s can't bind netlink multicast groups 6 and 32 | `frrk8s.enabled: false`; the dev stack uses L2 mode only |

## Known gaps

- After a node restart, new pods take 50 to 90 seconds to start, and UDS Core's pepr webhook has been seen not ready. Not yet diagnosed.
- `rungvx run` has no detached mode, so the package backgrounds the node itself, and nothing restarts it after a reboot.
- The package's actions are POSIX shell, so Windows (gvx's `whpx` backend) needs PowerShell versions. See the README's [compatibility table](../README.md#compatibility).
