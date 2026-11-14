#!/bin/sh
# T-10: the map engine works on its own, embedded in a minimal program.
#
# The two examples (one in C through the C interface, one in Zig) must give
# exactly what the lente tool gives, and must contain nothing of LENTE other
# than the engine.
#
# usage: check.sh <minimal-c> <minimal-zig> <lente> <mfmt.lua> <data.mfmt>
set -eu

example_c=$1
example_zig=$2
lente=$3
map=$4
data=$5

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fail() {
  echo "FAIL $1" >&2
  exit 1
}

"$example_c" "$map" mfmt "$data" >"$work/c.json" || fail "the C example did not parse the sample"
"$example_zig" "$map" mfmt "$data" >"$work/zig.json" || fail "the Zig example did not parse the sample"
"$lente" map "$data" --map mfmt --format json >"$work/tool.json" || fail "the lente tool did not parse the sample"
cmp -s "$work/c.json" "$work/tool.json" || fail "the C example and the tool disagree"
cmp -s "$work/zig.json" "$work/tool.json" || fail "the Zig example and the tool disagree"
grep -q '"status":"ok"' "$work/c.json" || fail "the parse was not complete"
echo "ok   both examples give the same JSON as the lente tool"

# The examples link the engine and nothing else of LENTE.
for binary in "$example_c" "$example_zig"; do
  if grep -q -a -e 'sqlite3_open' -e 'cs_disasm' "$binary"; then
    fail "$(basename "$binary") contains the database or the disassembler"
  fi
done
echo "ok   neither example contains the database or the disassembler"

# A file cut short: the embedder gets a partial tree and the reason.
head -c 18 "$data" >"$work/short.mfmt"
status=0
"$example_c" "$map" mfmt "$work/short.mfmt" >"$work/short.json" || status=$?
[ "$status" -eq 2 ] || fail "a truncated file should end with exit code 2, not $status"
grep -q '"status":"partial"' "$work/short.json" || fail "a truncated file should be reported as partial"
grep -q '"kind":"out_of_bounds"' "$work/short.json" || fail "the reason of the failure is missing"
echo "ok   a truncated file gives a partial result with its reason"

# The sandbox protects whoever embeds the engine, too.
cat >"$work/evil.lua" <<EOF
lente.map("evil", function(d)
  os.execute("touch $work/owned")
end)
EOF
status=0
"$example_c" "$work/evil.lua" evil "$data" >"$work/evil.json" || status=$?
[ "$status" -eq 2 ] || fail "a hostile map should end with exit code 2, not $status"
[ ! -e "$work/owned" ] || fail "a map ran a command on the host"
grep -q '"kind":"map_error"' "$work/evil.json" || fail "the hostile map was not reported as an error"
echo "ok   a hostile map cannot reach the host through the library"

echo "T-10 PASS"
