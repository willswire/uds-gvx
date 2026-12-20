# k3s's SQLite datastore stalls under load in gvx, and k3s exits at its first compaction

## Summary

k3s with its default datastore (SQLite through kine) should keep answering queries in milliseconds while a cluster is being deployed. In gvx, once a full UDS Core deployment loads the node, kine's queries take seconds, then about 30 s. The SQLite write-ahead log grows to the size of the database without being checkpointed. kine's first compaction overruns its fixed 5 s timeout, and k3s exits with `level=fatal msg="Transaction commit failed: sql: transaction has already been committed or rolled back"`. The same database file is fast inside gvx when the node is idle, so the stall only appears under load. Running k3s with embedded etcd (`--cluster-init`) avoids it.

## Environment

- Output of `rungvx version`: `rungvx v0.36.10002026113000`, commit `e23d2463326d203f7205d9e81643f394bc591f64` (2026-12-07), go1.27.4 linux/amd64. It was built with fixes for the Istio ambient issues (networking only; none touches storage).
- Host OS and version: Ubuntu 24.04.5 LTS, Linux 6.18; 4 vCPUs, 15 GiB RAM
- Host CPU architecture: `amd64`
- Execution backend: `systrap`

## Minimal Reproduction

We don't have a small reproduction yet. It takes a loaded cluster:

```sh
# The k3s node, as we run it (the data/cni links work around a separate issue:
# rungvx does not populate a new named volume from the image).
rungvx run --name uds --control -m 12g --cpus 4 -e IPTABLES_MODE=legacy --host-ca-certs \
  --hostname uds-server -p 127.0.0.1:6550:6443 -p 127.0.0.1:80:80 -p 127.0.0.1:443:443 \
  -rootfs-volume uds-root -v uds-rancher:/var/lib/rancher \
  --mount "type=bind,src=$PWD/kube,dst=/output" \
  --entrypoint /bin/sh ghcr.io/defenseunicorns/uds-k3d/k3s:v1.37.2-k3s1 -c '
    mount --make-rshared / && mkdir -p /var/lib/rancher/k3s/data/cni &&
    for p in bandwidth bridge cni firewall flannel host-local loopback portmap; do
      [ -e /var/lib/rancher/k3s/data/cni/$p ] || ln -s /bin/cni /var/lib/rancher/k3s/data/cni/$p; done &&
    exec /bin/k3s server --disable=traefik,metrics-server,servicelb,local-storage,gateway-api-crd \
      --write-kubeconfig=/output/kubeconfig.yaml'
# Then deploy the Zarf init package and UDS Core 1.18 (core-base, then
# core-identity-authorization) into it, with the kubeconfig in ./kube.
```

The node failed this way in two runs out of two. The first time was about 10 minutes into the deploy, while Keycloak was installing. The second was 8 minutes after restarting k3s from the same volumes. With `k3s server --cluster-init`, the same deployment completes, and the node has stayed up since.

## Diagnostics

kine's own `Slow SQL` log lines, from the first run:

- Simple `SELECT`s took 1.3–1.6 s.
- At `COMPACT compactRev=0 targetCompactRev=1000 currentRev=2506`, the compaction `DELETE` took 13.1 s, followed by the fatal error above.

After restarting k3s from the same volumes:

- Every simple `SELECT` took 32.5–32.7 s, close to kine's 30 s SQLite busy timeout.
- The compaction `DELETE` took 37.5 s, then k3s exited the same way.

The kube-apiserver logged `http: Handler timeout` on lease updates during the stall.

The database was in `/var/lib/rancher/k3s/server/db` on an `ext4lite` named volume (4 GB image, 9% used). After the second crash:

```
-rw-r--r--    1 root     root     100282368 Dec  8 04:03 state.db
-rw-r--r--    1 root     root        196608 Dec  8 04:04 state.db-shm
-rw-r--r--    1 root     root      95979552 Dec  8 04:04 state.db-wal
```

**What we ruled out**, each measured inside gvx v0.36 on the same `ext4lite` volume against the root filesystem, with the cluster stopped:

| Check | `ext4lite` volume | root filesystem |
|---|---|---|
| 200 random 4 KiB `pwrite` + `fdatasync` | 175 ms | 3 ms |
| 20,000 random 4 KiB `pread`s on a 100 MB file | 156 ms | 160 ms |
| 20,000 `fcntl` lock/unlock pairs | 240 ms | 238 ms |
| 2 separate `MAP_SHARED` mappings and `pread`/`pwrite` of one file see each other's writes (SQLite's `-shm`) | yes | yes |
| POSIX record locks are per process (lock via one fd, unlock via another; closing any fd releases) | yes | yes |
| kine's hot query on a copy of this `state.db` + WAL (pure-Go SQLite) | 7.7 ms, then 0.1 ms | 7.5 ms, then 0.1 ms |
| Same query on the host | 0.7 ms, then 0.03 ms | — |

So neither raw I/O, mmap coherence, record locks, nor the database itself explains the stall. It appears only with the full cluster running: about 20 pods, with load average around 4.4 on the sandbox's 4 CPUs. The ~30 s query times suggest SQLite connections waiting out the busy timeout on a lock that isn't released in time. That would fit a writer that is descheduled or blocked for long periods while holding it.

One unconfirmed observation from the same volume after the crash: `du -sh /var/lib/rancher/k3s/agent/containerd` ran for more than 10 minutes before we stopped it. A fresh tree of 20,000 files on a new `ext4lite` volume walks in about 250 ms, as fast as on the root filesystem, so we couldn't reproduce it in isolation.

Next steps we'd suggest: a sentry CPU or goroutine profile (`rungvx debug`) taken while the queries stall.
