#!/bin/sh
# Runs the F1 smoke test and cross-checks what it reports about the sample
# binaries against GNU binutils (readelf and objdump).
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
bin="$here/bin"
symbol=lente_sample_checksum

echo "== versions"
"$bin/lente-smoke" versions

echo "== lua sandbox"
"$bin/lente-smoke" sandbox "$here/scripts/sandbox_check.lua" "$here/scripts/runaway.lua"

checksums_before=$(sha256sum "$bin"/sample-*)

for arch in x86_64 aarch64; do
  sample="$bin/sample-$arch"
  tools="$arch-linux-gnu"

  echo "== disassembly: sample-$arch"
  listing=$("$bin/lente-smoke" disasm "$symbol" "$sample")
  printf '%s\n' "$listing"

  ours=$(printf '%s\n' "$listing" | sed -n 's/^# symbol=.* value=\([0-9a-f]*\) size=\([0-9]*\)$/\1 \2/p')
  theirs=$("$tools-readelf" -sW "$sample" | awk -v name="$symbol" '$8 == name { print $2, $3 }')
  if [ -z "$ours" ] || [ "$ours" != "$theirs" ]; then
    echo "FAIL symbol mismatch: lente='$ours' readelf='$theirs'" >&2
    exit 1
  fi
  echo "ok   symbol value and size match readelf ($theirs)"

  ours=$(printf '%s\n' "$listing" | awk '!/^#/ { print $1 }')
  theirs=$("$tools-objdump" -d --no-show-raw-insn --disassemble="$symbol" "$sample" \
    | awk '/^ +[0-9a-f]+:/ { sub(":", "", $1); print $1 }')
  if [ -z "$ours" ] || [ "$ours" != "$theirs" ]; then
    echo "FAIL instruction boundaries differ from objdump" >&2
    exit 1
  fi
  echo "ok   $(printf '%s\n' "$ours" | wc -l) instruction boundaries match objdump"
done

checksums_after=$(sha256sum "$bin"/sample-*)
if [ "$checksums_before" != "$checksums_after" ]; then
  echo "FAIL a sample binary changed during analysis" >&2
  exit 1
fi
echo "ok   sample binaries are byte-identical after analysis"

echo "RESULT: PASS"
