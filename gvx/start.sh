#!/bin/sh
# Copyright 2026 Defense Unicorns
# SPDX-License-Identifier: AGPL-3.0-or-later OR LicenseRef-Defense-Unicorns-Commercial

# Starts the uds-gvx node. The package fills in the ###ZARF_VAR_*### values
# and installs this as ~/.uds-gvx/NAME/start.sh. Run it again after stopping
# the node or rebooting the host:
#   nohup sh ~/.uds-gvx/NAME/start.sh > ~/.uds-gvx/NAME/node.log 2>&1 &
#
# Everything gvx needs is here, in one place. Each setting is a lesson:
#   -rootfs-volume   the root is RAM-backed otherwise, and CNI plugins
#                    installed to /bin (istio-cni) vanish on restart
#   IPTABLES_MODE    gvx implements the legacy iptables interface, not nft
#   --host-ca-certs  trust the host's CAs (corporate TLS proxies)
#   --make-rshared   no systemd: istio-cni needs / to be a shared mount
#   data/cni links   the image ships /var/lib/rancher/k3s/data/cni, and
#                    Docker copies it into a new volume, but rungvx does
#                    not: without it k3s picks /bin as the CNI directory,
#                    and UDS Core installs istio-cni to data/cni
#   --cluster-init   embedded etcd, not the default SQLite (kine): under
#                    UDS Core's load in gvx, kine's queries stall for
#                    ~30s, its WAL stops checkpointing, and its first
#                    compaction overruns a fixed 5s timeout, which k3s
#                    treats as fatal. The same database is fast in gvx
#                    when idle, so the stall is a gvx issue still open
set -eu

NAME="###ZARF_VAR_CLUSTER_NAME###"
DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)

cd "${DIR}/work"
exec "###ZARF_VAR_GVX###" run \
  --name "${NAME}" --control \
  -m "###ZARF_VAR_GVX_MEMORY###" --cpus "###ZARF_VAR_GVX_CPUS###" \
  -e IPTABLES_MODE=legacy \
  --host-ca-certs \
  --hostname "${NAME}-server" \
  -p "127.0.0.1:###ZARF_VAR_API_PORT###:6443" \
  -p "###ZARF_VAR_INGRESS_ADDR###:###ZARF_VAR_HTTP_PORT###:80" \
  -p "###ZARF_VAR_INGRESS_ADDR###:###ZARF_VAR_HTTPS_PORT###:443" \
  -rootfs-volume "${NAME}-root" \
  -v "${NAME}-rancher:/var/lib/rancher" \
  --mount "type=bind,src=${DIR}/images,dst=/var/lib/rancher/k3s/agent/images,ro" \
  --mount "type=bind,src=${DIR}/kube,dst=/output" \
  --entrypoint /bin/sh \
  "###ZARF_VAR_K3S_IMAGE###" -c '
    set -e
    mount --make-rshared /
    mkdir -p /var/lib/rancher/k3s/data/cni
    for p in bandwidth bridge cni firewall flannel host-local loopback portmap; do
      [ -e "/var/lib/rancher/k3s/data/cni/$p" ] || ln -s /bin/cni "/var/lib/rancher/k3s/data/cni/$p"
    done
    exec /bin/k3s server --cluster-init \
      --disable=traefik,metrics-server,servicelb,local-storage,gateway-api-crd \
      --kube-cloud-controller-manager-arg=requestheader-client-ca-file=/var/lib/rancher/k3s/server/tls/request-header-ca.crt \
      --kube-cloud-controller-manager-arg=client-ca-file=/var/lib/rancher/k3s/server/tls/client-ca.crt \
      --write-kubeconfig=/output/kubeconfig.yaml --write-kubeconfig-mode=600 \
      ###ZARF_VAR_K3S_EXTRA_ARGS###'
