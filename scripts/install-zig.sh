#!/bin/sh
# Downloads the pinned Zig release, verifies its SHA-256 and unpacks it.
# usage: install-zig.sh <path/to/toolchain.env> <install-dir>
set -eu

env_file=$1
dest=$2
case "$env_file" in
  /*) ;;
  *) env_file="$(pwd)/$env_file" ;;
esac
# shellcheck source=/dev/null
. "$env_file"

case "$(uname -m)" in
  x86_64) arch=x86_64; sha=$ZIG_SHA256_X86_64 ;;
  aarch64 | arm64) arch=aarch64; sha=$ZIG_SHA256_AARCH64 ;;
  *) echo "unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
curl -fsSLo "$tmp" "https://ziglang.org/download/${ZIG_VERSION}/zig-${arch}-linux-${ZIG_VERSION}.tar.xz"
echo "${sha}  ${tmp}" | sha256sum -c - >/dev/null

mkdir -p "$dest"
tar -xJf "$tmp" -C "$dest" --strip-components=1
echo "zig ${ZIG_VERSION} installed in ${dest}"
