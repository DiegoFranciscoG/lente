#!/bin/sh
# Line coverage with kcov, over the unit and integration tests and over the
# end-to-end checks of the command line.
#
# Thresholds of the project:
#   the map engine (src/engine)              at least 80 %
#   the business logic as a whole (src/)     at least 70 %
#
# Not counted: test files, the terminal adapter (src/tui/terminal.zig needs
# a real terminal; the end-to-end checks drive it through a pseudo-terminal)
# and the C interface (src/capi.zig, a thin layer exercised by lib-check).
#
# kcov follows the binaries with ptrace: inside Docker it needs a container
# started with --security-opt seccomp=unconfined.
#
# usage: run.sh <report-dir> <src-dir> <lente> <cli-check.sh> <lab-dir>
#               --tests <test binaries...> --samples <sample binaries...>
set -eu

absolute() { (cd "$(dirname "$1")" && printf '%s/%s\n' "$(pwd)" "$(basename "$1")"); }

mkdir -p "$1"
report=$(cd "$1" && pwd)
# kcov compares absolute paths: every path given may be relative.
src=$(cd "$2" && pwd)
lente=$(absolute "$3")
cli_check=$(absolute "$4")
lab=$(cd "$5" && pwd)
shift 5

tests=
samples=
mode=
for arg in "$@"; do
  case "$arg" in
    --tests) mode=tests ;;
    --samples) mode=samples ;;
    *)
      arg=$(absolute "$arg")
      if [ "$mode" = tests ]; then tests="$tests $arg"; else samples="$samples $arg"; fi
      ;;
  esac
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
raw="$work/raw"
filters="--include-path=$src --exclude-pattern=/tests.zig,/terminal.zig,/capi.zig"

# Unit and integration tests, each binary on its own. They run from the build
# root, as zig build test runs them: the paths of the sample targets they
# read may be relative to it.
for binary in $tests; do
  kcov $filters "$raw" "$binary" >"$work/test.log" 2>&1 || {
    echo "FAIL $(basename "$binary") did not pass under kcov" >&2
    tail -20 "$work/test.log" >&2
    exit 1
  }
done

# The end-to-end checks, with every call to lente traced.
wrapper="$work/lente"
cat >"$wrapper" <<EOF
#!/bin/sh
exec kcov $filters "$raw" "$lente" "\$@"
EOF
chmod +x "$wrapper"
# shellcheck disable=SC2086
if ! sh "$cli_check" "$wrapper" $samples "$lab" >"$work/cli.log" 2>&1; then
  echo "FAIL the end-to-end checks did not pass under kcov" >&2
  grep -E "^FAIL|checks passed" "$work/cli.log" >&2 || tail -20 "$work/cli.log" >&2
  exit 1
fi
grep "checks passed" "$work/cli.log"

# kcov merges every run written to the same folder into kcov-merged.
cp -r "$raw"/. "$report"/
merged="$report/kcov-merged/coverage.json"
[ -f "$merged" ] || { echo "FAIL kcov produced no merged report" >&2; exit 1; }

# One line per file in kcov's JSON:
#   {"file": "/abs/path.zig", "percent_covered": "88.07", "covered_lines": "385", "total_lines": "437"},
status=0
awk -v src="$src/" '
  /"file":/ {
    match($0, /"file": "[^"]*"/); file = substr($0, RSTART + 9, RLENGTH - 10)
    match($0, /"covered_lines": "[0-9]*"/); covered = substr($0, RSTART + 18, RLENGTH - 19) + 0
    match($0, /"total_lines": "[0-9]*"/); total = substr($0, RSTART + 16, RLENGTH - 17) + 0
    if (index(file, src) != 1) next
    path = substr(file, length(src) + 1)
    area = path
    sub(/\/.*/, "", area)
    if (area == path) area = "."
    area_covered[area] += covered; area_total[area] += total
    all_covered += covered; all_total += total
    printf "  %-34s %6.1f %%  (%d of %d lines)\n", path, total ? 100 * covered / total : 100, covered, total
  }
  END {
    print ""
    for (area in area_total) {
      printf "  %-34s %6.1f %%\n", area "/", 100 * area_covered[area] / area_total[area]
    }
    engine = area_total["engine"] ? 100 * area_covered["engine"] / area_total["engine"] : 0
    total = all_total ? 100 * all_covered / all_total : 0
    printf "\n  map engine  %6.1f %%  (threshold 80 %%)\n", engine
    printf "  all of src  %6.1f %%  (threshold 70 %%)\n", total
    ok = engine >= 80 && total >= 70
    print ok ? "COVERAGE PASS" : "COVERAGE FAIL"
    exit ok ? 0 : 1
  }
' "$merged" >"$report/summary.txt" || status=1
cat "$report/summary.txt"
exit "$status"
