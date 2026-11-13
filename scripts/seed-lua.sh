#!/bin/sh
# Puts the pinned Lua sources into the Zig package cache, so the build never
# has to reach lua.org. Zig packages are content-addressed: same files, same
# hash, whatever server they came from.
# usage: seed-lua.sh <path/to/toolchain.env>
set -eu

env_file=$1
case "$env_file" in
  /*) ;;
  *) env_file="$(pwd)/$env_file" ;;
esac
# shellcheck source=/dev/null
. "$env_file"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSLo "$tmp/lua.tar.gz" "${LUA_BASE_URL}/lua-${LUA_VERSION}.tar.gz"
echo "${LUA_SHA256}  ${tmp}/lua.tar.gz" | sha256sum -c - >/dev/null

# The unpacked tree is fetched instead of the tarball: with Zig 0.17.1
# `zig fetch <tarball>` caches an archive that later fails its own hash check.
mkdir "$tmp/lua"
tar -xzf "$tmp/lua.tar.gz" -C "$tmp/lua" --strip-components=1
hash=$(zig fetch "$tmp/lua")
if [ "$hash" != "$LUA_ZIG_HASH" ]; then
  echo "unexpected Lua package hash: $hash" >&2
  exit 1
fi
echo "lua ${LUA_VERSION} cached as ${hash}"
