# netfilter: `-m owner` drops packets in POSTROUTING, and `--socket-exists` is lost

### Description

Three bugs in the iptables `owner` match (`pkg/sentry/socket/netfilter/owner_matcher.go`, `owner_matcher_v1.go`, `extensions.go`):

1. **An `owner` rule outside `OUTPUT` drops every packet it is evaluated against**, even one that can never match. Linux allows `xt_owner` in `OUTPUT` and `POSTROUTING` and never drops a packet at match time.
2. **`--socket-exists` (`XT_OWNER_SOCKET`) is accepted but discarded.** The rule then matches as a bare `-m owner`, its negation is lost, and `iptables -D` with the same spec can't find it.
3. **Every match is dumped with revision 0.** `iptables-save` from iptables 1.8.10 (Ubuntu 24.04) prints `-m owner [unsupported revision]` for any owner rule, which is revision 1.

Together they break Istio's ambient mode. `istio-cni` installs this on every node ([istio/istio `cni/pkg/iptables/iptables.go`](https://github.com/istio/istio/blob/master/cni/pkg/iptables/iptables.go), the host probe-SNAT rule):

```
-t nat -A ISTIO_POSTRT -m owner --socket-exists -p tcp \
       -m set --match-set istio-inpod-probes-v4 dst -j SNAT --to-source 169.254.7.127
-t nat -A POSTROUTING -j ISTIO_POSTRT
```

With bug 1, every TCP packet the node sends through `nat POSTROUTING` is dropped, so the kubelet's probes fail for every pod on the node and the cluster falls into restart loops.

#### Linux vs gVisor

Linux 6.18:

```
no rules                                                       connected
nat POSTROUTING -p tcp -m owner --uid-owner 0 -j ACCEPT        connected
nat POSTROUTING -p tcp -m owner --uid-owner 4242 -j ACCEPT     connected
nat OUTPUT -p tcp -m owner --uid-owner 4242 -j ACCEPT          connected
filter OUTPUT -p tcp -m owner ! --socket-exists -j DROP        connected
iptables-save: -A OUTPUT -p tcp -m owner --socket-exists -j ACCEPT
iptables -D with the same spec: ok
```

gVisor (`31bd1e7`):

```
no rules                                                       connected
nat POSTROUTING -p tcp -m owner --uid-owner 0 -j ACCEPT        BLOCKED
nat POSTROUTING -p tcp -m owner --uid-owner 4242 -j ACCEPT     BLOCKED
nat OUTPUT -p tcp -m owner --uid-owner 4242 -j ACCEPT          connected
filter OUTPUT -p tcp -m owner ! --socket-exists -j DROP        BLOCKED
iptables-save: -A OUTPUT -p tcp -m owner [unsupported revision] -j ACCEPT
iptables -D with the same spec: FAILED
```

gVisor with the fix below:

```
no rules                                                       connected
nat POSTROUTING -p tcp -m owner --uid-owner 0 -j ACCEPT        connected
nat POSTROUTING -p tcp -m owner --uid-owner 4242 -j ACCEPT     connected
nat OUTPUT -p tcp -m owner --uid-owner 4242 -j ACCEPT          connected
filter OUTPUT -p tcp -m owner ! --socket-exists -j DROP        connected
iptables-save: -A OUTPUT -p tcp -m owner --socket-exists -j ACCEPT
iptables -D with the same spec: ok
```

#### Cause

**Bug 1.** Both `OwnerMatcher.Match` and `OwnerMatcherV1.Match` begin with:

```go
// Support only for OUTPUT chain.
if hook != stack.Output {
	return false, true
}
```

The second return value is `hotdrop`. Linux registers `xt_owner` for `LOCAL_OUT` and `POST_ROUTING`, and in `POSTROUTING` a forwarded packet simply has no socket and doesn't match.

**Bug 2.** `ownerMarshalerV1.unmarshal` reads only `XT_OWNER_UID` and `XT_OWNER_GID`, so `XT_OWNER_SOCKET` (`0x4`) is neither matched nor marshaled back, and the stored rule no longer equals the one the user gave.

**Bug 3.** `marshalEntryMatch` never sets `XTEntryMatch.Revision`. The conntrack match already patches the byte after the call for the same reason.

#### Suggested fix

I have a patch with tests and can open a pull request:

- Evaluate the match in `OUTPUT` and `POSTROUTING`, and return `(false, false)` elsewhere instead of hotdropping.
- Support `XT_OWNER_SOCKET`: match on `pkt.Owner != nil`, honor its inversion, and marshal it back.
- Have `marshalEntryMatch` take the matcher and write its name and revision, which replaces the conntrack match's fix-up.

The tests (`owner_matcher_test.go`) cover both revisions in every hook, `--socket-exists` and its inversion, the marshal round trip and the dumped revision. Each fails without the change.

### Steps to reproduce

1. Save the script below as `owner-match.sh`, and the two runners from the end of this section.
2. Run it in gVisor and, as a control, on Linux, as root:
   ```sh
   PEER_CMD='exec nc -lk 8080' unshare -n ./run-in-runsc.sh /path/to/runsc sh ./owner-match.sh
   PEER_CMD='exec nc -lk 8080' unshare -n ./run-on-linux.sh sh ./owner-match.sh
   ```

`owner-match.sh`:

```sh
#!/bin/sh
# iptables -m owner: rules in nat POSTROUTING and --socket-exists. Connects to
# a TCP listener at 10.0.0.2:8080 under different rules; on Linux every
# connection succeeds. Needs iptables-legacy and OpenBSD netcat.
IPT=iptables-legacy
conn() { nc -z -w 3 10.0.0.2 8080 >/dev/null 2>&1 && echo connected || echo BLOCKED; }
t() { label=$1; shift; $IPT -t nat -F; $IPT -F; "$@"; printf '%-62s %s\n' "$label" "$(conn)"; }

t "no rules"                                                true
t "nat POSTROUTING -p tcp -m owner --uid-owner 0 -j ACCEPT"     $IPT -t nat -A POSTROUTING -p tcp -m owner --uid-owner 0 -j ACCEPT
t "nat POSTROUTING -p tcp -m owner --uid-owner 4242 -j ACCEPT"  $IPT -t nat -A POSTROUTING -p tcp -m owner --uid-owner 4242 -j ACCEPT
t "nat OUTPUT -p tcp -m owner --uid-owner 4242 -j ACCEPT"       $IPT -t nat -A OUTPUT -p tcp -m owner --uid-owner 4242 -j ACCEPT
t "filter OUTPUT -p tcp -m owner ! --socket-exists -j DROP"     $IPT -A OUTPUT -p tcp -m owner ! --socket-exists -j DROP

$IPT -t nat -F; $IPT -F
$IPT -A OUTPUT -p tcp -m owner --socket-exists -j ACCEPT
echo "iptables-save: $($IPT-save -t filter | grep -- '-m owner')"
$IPT -D OUTPUT -p tcp -m owner --socket-exists -j ACCEPT 2>/dev/null && echo "iptables -D with the same spec: ok" || echo "iptables -D with the same spec: FAILED"
```

The scripts run the same way on gVisor and on Linux: the program under test sees `10.0.0.1/24` with a default route via `10.0.0.2`, which is the network namespace outside it. `run-in-runsc.sh` uses `runsc do`; `run-on-linux.sh` builds the same layout with a nested network namespace as the Linux control. `PEER_CMD`, if set, runs at `10.0.0.2`.

`run-in-runsc.sh`:

```sh
#!/bin/sh
# Runs CMD in runsc's netstack at 10.0.0.1/24; the network namespace outside
# the sandbox is 10.0.0.2, where PEER_CMD, if set, runs in the background.
# `runsc do` needs a default route to set its network up; --net-raw lets
# iptables work in the sandbox.
# Usage: unshare -n run-in-runsc.sh RUNSC CMD...
runsc=$1; shift
ip link set lo up
ip link add h0 type veth peer name h1
ip addr add 172.31.0.1/24 dev h0
ip link set h0 up; ip link set h1 up
ip route add default via 172.31.0.2 dev h0
[ -n "$PEER_CMD" ] && { sh -c "$PEER_CMD" </dev/null >/dev/null 2>&1 & peer=$!; }
"$runsc" --root="${TMPDIR:-/tmp}/runsc-root" --network=sandbox --net-raw --ignore-cgroups do -ip 10.0.0.1 -quiet "$@"
[ -n "$peer" ] && kill $peer
```

`run-on-linux.sh`:

```sh
#!/bin/sh
# Runs CMD on Linux in a network namespace at 10.0.0.1/24, the same layout as
# run-in-runsc.sh: the namespace outside is 10.0.0.2, where PEER_CMD, if set,
# runs in the background.
# Usage: unshare -n run-on-linux.sh CMD...
ip link set lo up
ip link add h0 type veth peer name h1
ip addr add 10.0.0.2/24 dev h0; ip link set h0 up
unshare -n sleep 600 & ns=$!; sleep 0.2
ip link set h1 netns $ns
[ -n "$PEER_CMD" ] && { sh -c "$PEER_CMD" </dev/null >/dev/null 2>&1 & peer=$!; }
nsenter -t $ns -n sh -c 'ip link set lo up; ip addr add 10.0.0.1/24 dev h1; ip link set h1 up; ip route add default via 10.0.0.2; "$@"' sh "$@"
kill $ns $peer
```

### runsc version

```shell
runsc version VERSION_MISSING
spec: 1.2.1
```

Built from source with `go build ./runsc`, with the sidecar binaries in `gvisor-bin/` next to it (`gvisor_sentry` from `./runsc/cmd/sentry`; the freestanding ones with the compiler flags of their `BUILD` rules).

### docker version (if using docker)

Not used: the repro runs with `runsc do`, platform `systrap`.

### uname

`Linux 6.18 x86_64` (Ubuntu 24.04.5 LTS)

### kubectl (if using Kubernetes)

Not needed for the repro. We found this running k3s v1.37 with Istio ambient (UDS Core 1.18) in [gvx](https://github.com/gfire-sigs/gvx) v0.36, which embeds the gVisor Sentry and carries the same code.

### repo state (if built from source)

`go` branch at `31bd1e7` (2026-12-07). Its sources are the same as `master` at `1935177`, where the fix below applies.

### runsc debug logs (if available)

Not needed: the repro output shows the behavior.
