#!/bin/sh
# Validate a deployed uds-gvx cluster, then restart it through its start.sh and validate again.
# Usage: tests/validate.sh [--no-restart]
# Env: CLUSTER_NAME (uds), GVX (rungvx), HTTP_PORT (80). Needs zarf and curl on PATH.
set -u
NAME=${CLUSTER_NAME:-uds}
GVX=${GVX:-rungvx}
HTTP_PORT=${HTTP_PORT:-80}
DIR="${HOME}/.uds-gvx/${NAME}"
HERE=$(cd "$(dirname "$0")" && pwd)
k() { zarf tools kubectl --context "gvx-${NAME}" "$@"; }
say() { printf '[%s] %s\n' "$(date +%T)" "$*"; }
fail() { say "FAIL: $*"; exit 1; }

# Wait up to $2 seconds until every pod in namespace $1 is Running and Ready (or Completed).
pods_ready() {
  start=$(date +%s)
  while :; do
    pods=$(k get pods -n "$1" --no-headers 2>/dev/null)
    bad=$(printf '%s\n' "$pods" | awk 'NF && $3!="Completed" { split($2,a,"/"); if (a[1]!=a[2] || $3!="Running") print "  "$1" "$2" "$3 }')
    [ -n "$pods" ] && [ -z "$bad" ] && return 0
    [ $(( $(date +%s) - start )) -lt "$2" ] || { say "$1 not ready after $2s:"; printf '%s\n' "$bad"; return 1; }
    sleep 5
  done
}

check_dev_stack() {
  k wait node --all --for=condition=Ready --timeout=120s >/dev/null || fail "node not Ready"
  pods_ready kube-system 180 || fail "kube-system"
  pods_ready uds-dev-stack 180 || fail "uds-dev-stack (MinIO)"
  say "pods ready"

  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://127.0.0.1:${HTTP_PORT}/")
  [ "$code" != 000 ] || fail "nothing answers on host port ${HTTP_PORT}"
  say "NGINX on 127.0.0.1:${HTTP_PORT} answers (HTTP $code)"

  k get configmap coredns-custom -n kube-system -o jsonpath='{.data.uds\.override}' | grep -q 'uds\\.dev' ||
    fail "CoreDNS uds.dev overrides missing"
  say "CoreDNS uds.dev overrides present"

  k delete namespace uds-gvx-test --ignore-not-found --wait=true --timeout=60s >/dev/null 2>&1
  k apply -f "${HERE}/dev-stack-probe.yaml" >/dev/null || fail "apply probes"
  k wait -n uds-gvx-test --for=jsonpath='{.status.loadBalancer.ingress[0].ip}' svc/lb --timeout=60s >/dev/null ||
    fail "MetalLB assigned no LoadBalancer IP"
  say "MetalLB assigned $(k get svc -n uds-gvx-test lb -o jsonpath='{.status.loadBalancer.ingress[0].ip}')"
  k wait -n uds-gvx-test --for=condition=Ready pod/rwx-a pod/rwx-b --timeout=120s >/dev/null || fail "RWX pods not Ready"
  k exec -n uds-gvx-test rwx-b -- cat /data/a.txt | grep -q from-a || fail "RWX volume not shared between pods"
  say "local-path RWX volume shared between pods"
  k delete namespace uds-gvx-test --wait=false >/dev/null
}

restart() {
  say "stopping node"
  "$GVX" stop -n "$NAME" >/dev/null 2>&1
  i=0; while "$GVX" ping -n "$NAME" >/dev/null 2>&1; do i=$((i+1)); [ $i -lt 30 ] || fail "node did not stop"; sleep 2; done
  say "starting node with ${DIR}/start.sh"
  nohup sh "${DIR}/start.sh" >"${DIR}/node.log" 2>&1 </dev/null &
  i=0; until k get --raw /readyz >/dev/null 2>&1; do
    i=$((i+1)); [ $i -lt 90 ] || fail "API not back after 180s"; sleep 2
  done
  say "API back after about $((i*2))s"
  # A fresh pod proves kubelet, containerd and CNI work now (node status can be stale after a restart).
  k delete pod smoke -n default --ignore-not-found >/dev/null 2>&1
  k run smoke -n default --image=public.ecr.aws/docker/library/alpine:3.20 --restart=Never -- true >/dev/null || fail "create smoke pod"
  k wait pod/smoke -n default --for=jsonpath='{.status.phase}'=Succeeded --timeout=150s >/dev/null ||
    { k describe pod smoke -n default | sed -n '/Events:/,$p'; fail "fresh pod did not run after restart"; }
  say "fresh pod ran"
  k delete pod smoke -n default --wait=false >/dev/null
}

say "validating cluster ${NAME}"
check_dev_stack
if [ "${1:-}" != "--no-restart" ]; then
  restart
  check_dev_stack
fi
say "PASS"
