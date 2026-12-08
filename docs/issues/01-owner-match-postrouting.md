# netfilter: `-m owner` drops packets in POSTROUTING, and `--socket-exists` is silently ignored

## Summary

An iptables `owner` rule in `nat POSTROUTING` should only match or not match, as on Linux. In gvx it drops every packet that reaches it, even a rule with no target or one that can never match. `--socket-exists` is also accepted but discarded, so the rule loses its meaning and its negation, and can't be deleted by its spec. `istio-cni` installs such a rule on every node, so with Istio ambient every kubelet probe on the node fails and pods restart in a loop.

## Environment

- Output of `rungvx version`: `rungvx v0.36.10002026113000`, commit `e23d2463326d203f7205d9e81643f394bc591f64` (2026-12-07), go1.27.4 linux/amd64
- Host OS and version: Ubuntu 24.04.5 LTS, Linux 6.18
- Host CPU architecture: `amd64`
- Execution backend: `systrap`

## Minimal Reproduction

`istio-cni` installs this on every node ([istio/istio `cni/pkg/iptables/iptables.go`](https://github.com/istio/istio/blob/master/cni/pkg/iptables/iptables.go), the host probe-SNAT rule):

```
-t nat -A ISTIO_POSTRT -m owner --socket-exists -p tcp \
       -m set --match-set istio-inpod-probes-v4 dst -j SNAT --to-source 169.254.7.127
-t nat -A POSTROUTING -j ISTIO_POSTRT
```

`repro.sh` needs only iptables (legacy), iproute2 and OpenBSD netcat. It makes TCP connections to a peer network namespace behind a veth pair under different `owner` rules:

```sh
# gvx
rungvx run --host-ca-certs -v "$PWD:/repro:ro" alpine:3.20 sh /repro/repro.sh

# Linux control, in a throwaway network namespace
unshare -n -m sh -c 'mount --make-rprivate / && ip link set lo up && sh ./repro.sh'
```

```sh
#!/bin/sh
# Repro: iptables `-m owner` in nat/POSTROUTING drops packets in gVisor/gvx.
# On Linux every case prints "connected": rules without a target, or whose
# match fails, never change a packet's fate.
if command -v apk >/dev/null; then apk add -q iptables iptables-legacy iproute2 netcat-openbsd >/dev/null || exit 1; fi
IPT=iptables-legacy

# Peer in its own netns behind a veth pair, with a TCP listener on :8080.
ip netns add peer
ip link add veth0 type veth peer name veth1 && ip link set veth1 netns peer
ip addr add 10.99.0.1/24 dev veth0 && ip link set veth0 up
ip -n peer addr add 10.99.0.2/24 dev veth1 && ip -n peer link set veth1 up && ip -n peer link set lo up
ip netns exec peer sh -c 'nc -lk 8080 </dev/null >/dev/null 2>&1 &'; sleep 1

conn() { nc -z -w 3 10.99.0.2 8080 >/dev/null 2>&1 && echo connected || echo BLOCKED; }
t() { label=$1; shift; $IPT -t nat -F; $IPT -F; "$@"; printf '%-58s %s\n' "$label" "$(conn)"; }

echo "## Bug 1: owner match outside OUTPUT drops the packet (Linux: all connected)"
t "no rules"                                          true
t "nat POSTROUTING -p tcp -m owner --uid-owner 0"     $IPT -t nat -A POSTROUTING -p tcp -m owner --uid-owner 0
t "nat POSTROUTING -p tcp -m owner --uid-owner 4242"  $IPT -t nat -A POSTROUTING -p tcp -m owner --uid-owner 4242
t "nat OUTPUT      -p tcp -m owner --uid-owner 4242"  $IPT -t nat -A OUTPUT -p tcp -m owner --uid-owner 4242

echo "## Bug 2: --socket-exists is silently dropped"
$IPT -t nat -F; $IPT -F
$IPT -A OUTPUT -p tcp -m owner --socket-exists -j ACCEPT
echo "iptables-save shows:  $($IPT-save -t filter | grep -- '-m owner')   (Linux: ... -m owner --socket-exists ...)"
$IPT -D OUTPUT -p tcp -m owner --socket-exists -j ACCEPT 2>/dev/null && echo "delete by spec:       ok" || echo "delete by spec:       FAILED (Linux: ok)"
$IPT -F
t "filter OUTPUT -p tcp -m owner ! --socket-exists -j DROP" $IPT -A OUTPUT -p tcp -m owner ! --socket-exists -j DROP
echo "   (Linux: connected - a locally generated packet always has a socket)"
```

## Diagnostics

| Case | Linux 6.18 | gvx v0.36 | gvx v0.36 + patch |
|---|---|---|---|
| `nat POSTROUTING -p tcp -m owner --uid-owner 0` (no target) | connected | **BLOCKED** | connected |
| `nat POSTROUTING -p tcp -m owner --uid-owner 4242` (never matches) | connected | **BLOCKED** | connected |
| `nat OUTPUT -p tcp -m owner --uid-owner 4242` | connected | connected | connected |
| `iptables-save` of `-m owner --socket-exists` | `-m owner --socket-exists` | **`-m owner`** | `-m owner --socket-exists` |
| `iptables -D` with the same `--socket-exists` spec | ok | **fails** | ok |
| `filter OUTPUT -p tcp -m owner ! --socket-exists -j DROP` | connected | **BLOCKED** | connected |

gvx v0.36:

```
## Bug 1: owner match outside OUTPUT drops the packet (Linux: all connected)
no rules                                                   connected
nat POSTROUTING -p tcp -m owner --uid-owner 0              BLOCKED
nat POSTROUTING -p tcp -m owner --uid-owner 4242           BLOCKED
nat OUTPUT      -p tcp -m owner --uid-owner 4242           connected
## Bug 2: --socket-exists is silently dropped
iptables-save shows:  -A OUTPUT -p tcp -m owner -j ACCEPT   (Linux: ... -m owner --socket-exists ...)
delete by spec:       FAILED (Linux: ok)
filter OUTPUT -p tcp -m owner ! --socket-exists -j DROP    BLOCKED
   (Linux: connected - a locally generated packet always has a socket)
```

**Cause.** Both `OwnerMatcher.Match` and `OwnerMatcherV1.Match` (`pkg/sentry/socket/netfilter/owner_matcher.go`, `owner_matcher_v1.go`) begin with:

```go
// Support only for OUTPUT chain.
if hook != stack.Output {
    return false, true // hotdrop
}
```

Linux registers `xt_owner` for `LOCAL_OUT` and `POST_ROUTING` and never drops at match time. In `POSTROUTING`, a forwarded packet simply has no owning socket. Separately, `ownerMarshalerV1.unmarshal` reads only `XT_OWNER_UID` and `XT_OWNER_GID`, so `XT_OWNER_SOCKET` (`0x4`) is lost and can't be marshalled back.

**Proposed fix.** The attached `0001-fix-netfilter-allow-the-owner-match-in-POSTROUTING-a.patch` (applies with `git am` on v0.36.10002026113000):

- Evaluates the match in `POSTROUTING` as well as `OUTPUT`. A packet without an owner simply doesn't match UID or GID.
- Matches `--socket-exists` on whether the packet has an owner, honoring its inversion.
- Keeps the bit, so `iptables-save` and delete-by-spec round-trip.

It includes unit tests that fail without the change. With it, k3s v1.37 with Istio 1.32 ambient runs in gvx.

The same code is in upstream gVisor (`go` branch at `31bd1e7`, 2026-12-07), so this may also be worth reporting there.
