# Populate a new named volume from the image, as Docker does

## Problem Statement

When a new, empty named volume is mounted over a directory that has content in the image, Docker copies that content into the volume before the container starts. Images rely on this: they ship files under the paths they expect a volume on. `rungvx run -v NAME:DST` leaves the new volume empty and hides the image's files. gvx already copies image content into the anonymous volumes an image declares with `VOLUME` (`fs.image_volume.max_copy_bytes` and `max_copy_entries` in `docs/tunables.md`), but not into named volumes.

We hit this running k3s in gvx, using the image `ghcr.io/defenseunicorns/uds-k3d/k3s:v1.37.2-k3s1` with `-v NAME:/var/lib/rancher`. The image ships CNI plugin links under `/var/lib/rancher/k3s/data/cni`, and k3s picks its CNI binary directory by where it finds them. On the empty volume, k3s fell back to `/bin`. Istio's CNI plugin, installed by UDS Core into `/var/lib/rancher/k3s/data/cni`, was then never found ("failed to find plugin istio-cni in path [/bin]"), and no pod could start. Our workaround recreates the links in the node's start script.

Reproduction with gvx v0.36.10002026113000 (`linux/amd64`, `systrap`):

```sh
$ rungvx run alpine:3.20 ls /lib/apk/db
installed
lock
scripts.tar
triggers
$ rungvx run -v popvol:/lib/apk/db alpine:3.20 ls -la /lib/apk/db
total 5
drwxr-xr-x    2 root     root          4096 Dec  8 12:19 .
drwxr-xr-x    1 root     root            57 Apr 15  2026 ..
```

With Docker, `docker run -v popvol:/lib/apk/db alpine:3.20 ls /lib/apk/db` lists the four files and leaves them in the volume.

## Proposed Behavior

When `-v NAME:DST` or `--mount type=volume,src=NAME,dst=DST` creates a new named volume, or mounts an empty one, and `DST` has content in the image, copy that content into the volume before the guest starts. This matches Docker. Reuse the copy that already populates image-declared volumes, under the same `fs.image_volume.*` limits. As in Docker, a `nocopy` mount option (`--mount type=volume,...,volume-nocopy`) could turn it off.

## Target Platforms and Trade-Offs

- Target host platforms: all (`darwin/arm64`, `windows/amd64`, `windows/arm64`, `linux/amd64`, `linux/arm64`, `android/arm64`); the copy happens in the sandbox at boot.
- Expected isolation tier: Tier 2 sibling file, next to the existing image-volume copy in `pkg/gvx/image_volumes.go`.
- Security or host-lockdown implications: none new. The copy reads image layers that are already open and writes to a volume that is already mounted, before lockdown, under the existing size and entry limits.
