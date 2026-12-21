#!/bin/sh
# Builds rungvx with the fixes Istio ambient (UDS Core) needs, until they
# land upstream. See README.md in this directory.
#
# Usage: build-rungvx.sh OUTPUT
#
# Fetches gvx at the release these patches were made against, applies them,
# builds with gvx's own reproducible build script, and on macOS signs the
# binary with the Hypervisor.framework entitlement. Needs git, Go 1.21 or
# newer (the build downloads the Go toolchain gvx pins) and, on macOS,
# codesign.
set -eu

out=${1:?usage: build-rungvx.sh OUTPUT}
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
base=755c432b8f5fd334e2a7b13c19ad9a9a17a149a7 # v0.41.10052026121400

mkdir -p -- "$(dirname -- "$out")"
out=$(CDPATH= cd -- "$(dirname -- "$out")" && pwd)/$(basename -- "$out")
src=$(mktemp -d "${TMPDIR:-/tmp}/gvx-ambient.XXXXXX")
trap 'rm -rf "$src"' EXIT

git -C "$src" init -q
git -C "$src" fetch -q --depth 1 https://github.com/gfire-sigs/gvx "$base"
git -C "$src" checkout -q FETCH_HEAD
git -C "$src" -c user.name=build -c user.email=build@localhost -c commit.gpgsign=false am -q "$here"/*.patch

"$src/scripts/repro-build.sh" "$out" ./cmd/rungvx

if [ "$(uname -s)" = Darwin ]; then
	codesign --sign - --entitlements "$src/entitlements.plist" --force "$out"
fi
"$out" --version
