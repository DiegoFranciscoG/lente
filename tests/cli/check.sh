#!/bin/sh
# End-to-end checks of the `lente` command: exit codes, output and the rules
# the tool promises (protected targets stop, disassembly needs an origin, a
# hostile map cannot touch the machine, the same input gives the same JSON).
#
# usage: check.sh <lente> <sample-binary>... [<lab-folder>]
set -u

# The build may pass paths relative to the build root, and the checks run in
# a folder of their own: every path is made absolute first.
absolute() { (cd "$(dirname "$1")" && printf '%s/%s\n' "$(pwd)" "$(basename "$1")"); }

lente=$(absolute "$1")
shift
x86= ; arm64= ; object= ; lab=
for file in "$@"; do
  case "$(basename "$file")" in
    sample-x86_64) x86=$(absolute "$file") ;;
    sample-aarch64) arm64=$(absolute "$file") ;;
    sample-object*) object=$(absolute "$file") ;;
    lab) lab=$(cd "$file" && pwd) ;;
  esac
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
export LENTE_LANG=en
unset LENTE_AUTHOR NO_COLOR 2>/dev/null || true

passed=0
failed=0

ok() { passed=$((passed + 1)); }
bad() {
  failed=$((failed + 1))
  echo "FAIL $1" >&2
}

# run <description> <expected exit code> <command...>: output goes to ./out and ./err
run() {
  description=$1
  expected=$2
  shift 2
  "$@" >out 2>err
  status=$?
  if [ "$status" -eq "$expected" ]; then
    ok
  else
    bad "$description: exit code $status, expected $expected"
    sed 's/^/     | /' err >&2
  fi
}

# has <file> <text> <description>
has() {
  if grep -qF -- "$2" "$1"; then ok; else
    bad "$3: '$2' not found"
    sed 's/^/     | /' "$1" | head -12 >&2
  fi
}

# lacks <file> <text> <description>
lacks() {
  if grep -qF -- "$2" "$1"; then bad "$3: '$2' should not appear"; else ok; fi
}

# ---- sample files ------------------------------------------------------------
cp "$x86" target
cp "$arm64" target-arm64
cp "$object" target.o
# MFMT version 2, 3 x 2 pixels, one channel.
printf 'MFMT\002\000\003\000\000\000\002\000\000\000\001abcdef' >image.mfmt
printf 'MFMT\002\000\003\000\000\000\002\000\000\000\001abc' >short.mfmt
# A LARC archive that declares its entries encrypted.
printf 'LARC\001\001\000\000' >locked.larc
# What `openssl enc` writes: a salt header followed by ciphertext.
printf 'Salted__\001\002\003\004\005\006\007\010\212\021\134\360\003\231' >secret.enc
printf 'plain text with a link https://example.test/docs and nothing else\n' >notes.txt
before=$(sha256sum target target-arm64 target.o image.mfmt secret.enc)

# ---- usage ---------------------------------------------------------------------
run "no arguments" 1 "$lente"
has err "Usage: lente <command>" "help on stderr"
run "help" 0 "$lente" help
has out "Static and read-only" "help text"
run "--help" 0 "$lente" --help
run "version" 0 "$lente" version
has out "lente 0." "version of the tool"
has out "capstone 5.0.9" "version of Capstone"
has out "sqlite 3." "version of SQLite"
run "unknown command" 1 "$lente" frobnicate
has err "unknown command: 'frobnicate'" "unknown command message"
run "unknown option" 1 "$lente" hex target --nope
has err "unknown option: '--nope'" "unknown option message"
run "missing argument" 1 "$lente" info
has err "missing argument: <file>" "missing argument message"
run "too many arguments" 1 "$lente" info target extra
run "missing file" 1 "$lente" info does-not-exist
has err "cannot open 'does-not-exist'" "missing file message"
run "option without value" 1 "$lente" hex target --offset
run "bad number" 1 "$lente" hex target --offset twelve
LENTE_LANG=es "$lente" info >out 2>err
has err "falta un argumento" "messages in Spanish"

# ---- views -----------------------------------------------------------------------
run "info" 0 "$lente" info target
has out "elf (ELF executable, object or shared library)" "detected type"
has out "$(sha256sum target | cut -d' ' -f1)" "sha256 matches sha256sum"
has out "protection  none" "no protection"
run "hex" 0 "$lente" hex target --offset 0 --length 0x10
has out "00000000  7F 45 4C 46 02 01 01 00  00 00 00 00 00 00 00 00  |.ELF............|" "hex dump line"
run "hex with offset and width" 0 "$lente" hex image.mfmt --offset 4 --length 8 --width 8
has out "00000004  02 00 03 00  00 00 02 00  |........|" "hex dump at an offset"
run "hex past the end" 0 "$lente" hex image.mfmt --offset 0x1000
run "entropy" 0 "$lente" entropy target --block 65536
has out "bits per byte" "entropy summary"
run "strings" 0 "$lente" strings target --min 6
has out "lente_sample_checksum" "a symbol name among the strings"
run "strings, one encoding" 0 "$lente" strings target --utf16
lacks out "ascii" "only UTF-16 strings were asked for"
run "find bytes" 0 "$lente" find target "7F 45 4C 46"
has out "0x00000000" "ELF signature at offset zero"
run "find with a wildcard" 0 "$lente" find image.mfmt "4D ?? 4D 54"
has out "0x00000000" "wildcard match"
run "find text" 0 "$lente" find notes.txt --text "link"
has out "0x00000012" "text match"
run "find nothing" 0 "$lente" find notes.txt --text "absent"
has err "no matches" "no matches message"
run "bad pattern" 1 "$lente" find target "7F 4"
run "scan" 0 "$lente" scan notes.txt
has out "https://example.test/docs" "address found by scan"

# ---- maps ------------------------------------------------------------------------
run "maps" 0 "$lente" maps
has out "elf" "elf map listed"
has out "mfmt" "mfmt map listed"
has out "larc" "larc map listed"
run "map by signature" 0 "$lente" map image.mfmt
has out "pixels" "field of the MFMT map"
run "map by name" 0 "$lente" map target --map elf --format paths
has out "elf.header.e_machine	18	2	u16le	62	X86_64" "path view"
run "unknown map" 1 "$lente" map target --map nope
has err "there is no map called 'nope'" "unknown map message"
run "unknown format" 1 "$lente" map target --format xml
run "no map for the type" 1 "$lente" map notes.txt
has err "there is no map for this type of file" "no map message"
run "json" 0 "$lente" map image.mfmt --format json
has out '"status":"ok"' "status in JSON"
has out '"name":"pixels","type":"array","offset":15,"length":6,"element":"u8","count":6,"values":[97,98,99,100,101,102]' "array in JSON"
run "pretty json" 0 "$lente" map image.mfmt --format json-pretty
has out '  "format": "lente-tree",' "indented JSON"

# T-11: the same file and map give the same bytes, in separate processes.
"$lente" map target --format json >first.json 2>/dev/null
"$lente" map target --format json >second.json 2>/dev/null
if [ -s first.json ] && cmp -s first.json second.json; then ok; else bad "T-11: two runs gave different JSON"; fi
lacks first.json "$work" "T-11: no path of the host in the JSON"

# A file cut short: a partial tree, exit code 2 and the offset of the problem.
run "truncated file" 2 "$lente" map short.mfmt
has out "channels" "fields before the failure are shown"
has err "the map 'mfmt' stopped at 0xF: array 'pixels' needs 6 bytes but only 3 remain" "failure with its offset"
has err "at mfmt.lua:" "line of the map"

# A map of our own, from a file and from a directory.
mkdir maps
cat >maps/note.lua <<'EOF'
lente.map("note", { version = "0.1", description = "first line of a text file" }, function(d)
  d:string("first_word", 5)
end)
EOF
run "map from a file" 0 "$lente" map notes.txt --map maps/note.lua
has out '"plain"' "value read by the custom map"
run "maps from a directory" 0 "$lente" maps --maps maps
has out "first line of a text file" "custom map listed"
run "map from a directory by name" 0 "$lente" map notes.txt --maps maps --map note
printf 'local unused = 1\n' >empty.lua
run "file without a map" 1 "$lente" map notes.txt --map empty.lua
has err "defines no map" "no map defined message"
printf 'lente.map("broken", function(d)\n  d:u8(\nend)\n' >broken.lua
run "map with a syntax error" 1 "$lente" map notes.txt --map broken.lua
has err "broken.lua:3:" "syntax error with its line"

# T-02 from the outside: a hostile map cannot reach the machine or hang it.
cat >evil.lua <<EOF
lente.map("evil", function(d)
  os.execute("touch $work/owned")
end)
EOF
run "map that tries to run a command" 2 "$lente" map notes.txt --map evil.lua
has err "attempt to index a nil value" "os is not there"
cat >writer.lua <<EOF
lente.map("writer", function(d)
  local file = io.open("$work/owned", "w")
  file:write("x")
end)
EOF
run "map that tries to write a file" 2 "$lente" map notes.txt --map writer.lua
if [ -e owned ]; then bad "T-02: a map created a file on the host"; else ok; fi
printf 'lente.map("endless", function(d) while true do end end)\n' >endless.lua
run "map that never ends" 2 "$lente" map notes.txt --map endless.lua
has err "instructions" "stopped by the instruction budget"

# ---- T-09: protected targets ---------------------------------------------------------
run "info on an encrypted file" 0 "$lente" info secret.enc
has out "protection  encrypted (OpenSSL encrypted data with a salt header)" "protection is identified"
has out "not analysed" "entropy is not measured"
for command in hex entropy strings scan; do
  run "$command on an encrypted file" 3 "$lente" "$command" secret.enc
  has err "analysis stopped" "$command stops"
done
run "find on an encrypted file" 3 "$lente" find secret.enc "00"
run "map on an encrypted file" 3 "$lente" map secret.enc --map elf
run "disasm on an encrypted file" 3 "$lente" disasm secret.enc --origin own
has err "LENTE does not decrypt or bypass protections" "the refusal says why"
run "archive that declares itself encrypted" 3 "$lente" map locked.larc
has err "the archive declares its entries as encrypted" "reason given by the map"
lacks out "entries" "nothing behind the declaration is read"

# ---- disassembly ---------------------------------------------------------------------
run "disasm without an origin" 1 "$lente" disasm target --name lente_sample_checksum
has err "declare where the binary comes from" "origin is required"
run "disasm with an origin that does not allow it" 1 "$lente" disasm target --origin public_format
run "disasm with an unknown origin" 1 "$lente" disasm target --origin found_online
run "list of code" 0 "$lente" disasm target --origin own
has out "lente_sample_checksum" "function offered as code"
run "disasm x86-64" 0 "$lente" disasm target --origin own --name lente_sample_checksum
has out "push    rbp" "x86-64 instruction"
has out "ret" "function ends"
cp out listing-x86
run "disasm aarch64" 0 "$lente" disasm target-arm64 --origin free_software --name lente_sample_checksum
has out "aarch64" "architecture in the heading"
cp out listing-arm64
run "disasm with a limit" 0 "$lente" disasm target --origin own --name text --limit 3
if [ "$(wc -l <out)" -eq 4 ]; then ok; else bad "limit: expected a heading and 3 instructions"; fi
run "disasm of an object file" 0 "$lente" disasm target.o --origin authorized --name main
run "disasm of unknown code" 1 "$lente" disasm target --origin own --name nope
has err "there is no code called 'nope'" "unknown code message"
run "disasm of a file without code" 1 "$lente" disasm image.mfmt --origin own
has err "the map marked no code" "no code message"

# T-08 from the outside: the same instruction boundaries as objdump.
compare_objdump() {
  objdump=$1-objdump
  if ! command -v "$objdump" >/dev/null 2>&1; then
    echo "note: $objdump is not installed; boundary comparison skipped" >&2
    return
  fi
  ours=$(awk 'NR > 1 { print tolower($1) }' "$3" | sed 's/^0*//')
  theirs=$("$objdump" -d --no-show-raw-insn --disassemble=lente_sample_checksum "$2" |
    awk '/^ +[0-9a-f]+:/ { sub(":", "", $1); print $1 }')
  if [ -n "$ours" ] && [ "$ours" = "$theirs" ]; then ok; else bad "T-08: instruction boundaries differ from $objdump"; fi
}
compare_objdump x86_64-linux-gnu target listing-x86
compare_objdump aarch64-linux-gnu target-arm64 listing-arm64

# ---- workshop --------------------------------------------------------------------------
run "workshop without a terminal" 1 "$lente" open target
has err "needs an interactive terminal" "a terminal is required"
run "render a frame" 0 env LANG=C.UTF-8 "$lente" open target --render 100x20
has out "LENTE" "brand in the title bar"
has out "[STRUCTURE]" "the pane with the keyboard is marked"
has out "7F 45 4C 46" "bytes of the file"
run "render after scripted keys" 0 env LANG=C.UTF-8 "$lente" open target --render 100x20 --keys "<down><right><down><down>"
has out "elf.header.e_type = 2 EXEC" "selected field in the detail line"
has out "[02 00]" "selected bytes between brackets"
run "render in plain ASCII" 0 env LANG=C "$lente" open target --render 100x20
if LC_ALL=C grep -q '[^ -~]' out; then bad "ASCII mode printed something outside ASCII"; else ok; fi
run "render as a picture" 0 "$lente" open target --render 100x20 --svg
has out "<svg xmlns" "SVG output"
run "bad size" 1 "$lente" open target --render huge
has err "is not a valid size" "bad size message"
run "workshop with an origin that does not allow code" 1 "$lente" open target --origin stolen --render 100x20
run "workshop on an encrypted file" 3 "$lente" open secret.enc --render 100x20
run "workshop without a map" 0 "$lente" open notes.txt --render 100x16
has out "no map: hex view only" "bytes are shown without a map"

# The real thing, on a pseudo-terminal: it starts, draws, and leaves on q,
# with the colour mode the environment asks for.
if command -v script >/dev/null 2>&1; then
  # run_tty <name> <environment>
  run_tty() {
    (
      timeout 3 tail -f /dev/null
      printf 'j'
      timeout 1 tail -f /dev/null
      printf 'q'
    ) | timeout 30 script -qec "stty rows 30 cols 120; env $2 LANG=C.UTF-8 TERM=xterm-256color $lente open target" /dev/null >"tty-$1.out" 2>&1
    status=$?
    if [ "$status" -eq 0 ]; then ok; else bad "the workshop did not leave cleanly on a terminal ($1, exit code $status)"; fi
  }
  # count <pattern> <file>: colour sequences of one kind in a recording.
  count() { grep -aoE "$1" "$2" | wc -l; }
  sixteen='\[(3[0-7]|9[0-7])m'
  truecolor='\[38[;:]2[;:]'

  run_tty ansi16 "NO_COLOR="
  sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g' tty-ansi16.out | tr -d '\r' >tty.txt
  has tty.txt "LENTE" "title drawn on the terminal"
  has tty-ansi16.out "1049l" "the screen is restored on the way out"
  if [ "$(count "$sixteen" tty-ansi16.out)" -gt 0 ]; then ok; else bad "no 16-colour sequences without true colour"; fi

  run_tty truecolor "COLORTERM=truecolor"
  if [ "$(count "$truecolor" tty-truecolor.out)" -gt 0 ]; then ok; else bad "no true-colour sequences with COLORTERM=truecolor"; fi

  run_tty nocolor "NO_COLOR=1"
  if [ "$(count "$sixteen|$truecolor" tty-nocolor.out)" -eq 0 ]; then ok; else bad "colour sequences with NO_COLOR set"; fi
else
  echo "note: script is not installed; the terminal run was skipped" >&2
fi

# ---- project ---------------------------------------------------------------------------
run "targets without a project" 1 "$lente" targets
has err "there is no project here" "project is required"
run "init" 0 "$lente" init
has out "project created: lente.db" "project created"
run "init twice" 1 "$lente" init
run "empty project" 0 "$lente" targets
has out "the project has no targets" "no targets yet"
run "add without an origin" 1 "$lente" add target
run "add with an unknown origin" 1 "$lente" add target --origin stolen
has err "Values: authorized, free_software, own, public_format" "valid origins come from the catalog"
run "add with an unknown protection" 1 "$lente" add target --origin own --protection maybe
has err "Values: encrypted, none, protected" "valid protections come from the catalog"
run "add" 0 "$lente" add target --origin own
has out "target registered: target (own)" "target registered"
run "add again" 0 "$lente" add target --origin own
has out "already registered" "the hash identifies the file"
run "add by absolute path" 0 "$lente" add "$work/target.o" --origin free_software
has out "target registered: target.o (free_software)" "absolute paths are reduced to the name"
run "targets" 0 "$lente" targets
has out "own" "origin listed"
lacks out "$work" "no folder of the host is stored"
run "info on a registered file" 0 "$lente" info target
has out "origin      own" "origin shown by info"
run "disasm takes the origin from the project" 0 "$lente" disasm target --name lente_sample_checksum
run "note" 0 env LENTE_AUTHOR=analyst-01 "$lente" note target 0x12 2 e_machine "EM_X86_64 (62)"
has out "annotation saved at 0x12 (+2)" "annotation saved"
run "note without a comment" 0 "$lente" note target 0 4 magic
run "note outside the file" 1 "$lente" note target 0xfffffff 4 outside
has err "annotation range exceeds the target size" "the schema refuses the range"
run "note on an unregistered file" 1 "$lente" note image.mfmt 0 4 magic
has err "is not registered in the project" "target must be registered"
run "notes" 0 "$lente" notes target
has out "0x00000012 +2      e_machine  EM_X86_64 (62)  [analyst-01]" "annotation listed"
has out "0x00000000 +4      magic" "annotations ordered by offset"
run "notes of a file without any" 0 "$lente" notes target.o
has out "no annotations" "no annotations message"
run "map of a registered file" 0 "$lente" map target --format paths
run "scan of a registered file" 0 "$lente" scan target

# A target declared protected stops even though nothing in its bytes says so.
run "add as protected" 0 "$lente" add target-arm64 --origin own --protection protected
run "map of a declared target" 3 "$lente" map target-arm64
has err "declared by the analyst" "the declaration is the reason"
run "disasm of a declared target" 3 "$lente" disasm target-arm64 --name main
run "info of a declared target" 0 "$lente" info target-arm64
has out "protection  protected (declared by the analyst)" "declared protection shown"
# A detected protection is stored without being asked for.
run "add an encrypted file" 0 "$lente" add secret.enc --origin own
run "targets with protection" 0 "$lente" targets
has out "encrypted" "detected protection stored"

# A project with the demo data.
mkdir demo && cd demo
run "init with demo data" 0 "$lente" init --demo
run "demo targets" 0 "$lente" targets
has out "samples/checksum-x86_64" "demo target"
has out "samples/vault.bin" "demo protected target"
cd ..

# ---- practice lab ------------------------------------------------------------------------
if [ -n "$lab" ]; then
  mkdir labwork && cd labwork
  cp -r "$lab" lab
  run "lab list" 0 "$lente" lab list
  has out "[ ] 01-firma" "challenges listed, none solved"
  has out "Where LENTE stops" "titles in the language of the user"
  run "lab show" 0 "$lente" lab show 02-pixeles
  has out "file        lab/files/02-mosaico.mfmt" "file of the challenge"
  has out "question    How many pixels" "question"
  run "lab show of an unknown challenge" 1 "$lente" lab show 99-nope
  run "lab without an action" 1 "$lente" lab
  run "lab with an unknown action" 1 "$lente" lab cheat
  run "lab check, wrong answer" 1 "$lente" lab check 01-firma png
  has out "not yet" "wrong answer message"
  run "lab check without a project" 0 "$lente" lab check 01-firma " MFMT "
  has out "correct: 10 points" "answers are normalised"
  has out "the score is not kept" "no project, no score"
  run "lab score without a project" 1 "$lente" lab score
  run "init for the lab" 0 "$lente" init

  # Each challenge solved with LENTE itself, as a student would.
  "$lente" info lab/files/01-desconocido >out 2>&1
  answer=$(awk '$1 == "type" { print $2 }' out)
  run "lab check 01" 0 "$lente" lab check 01-firma "$answer"
  "$lente" map lab/files/02-mosaico.mfmt --format paths >out 2>&1
  width=$(awk -F '\t' '$1 == "mfmt.width" { print $5 }' out)
  height=$(awk -F '\t' '$1 == "mfmt.height" { print $5 }' out)
  run "lab check 02" 0 "$lente" lab check 02-pixeles "$((width * height))"
  "$lente" map lab/files/03-album.larc --format paths >out 2>&1
  image=$(awk -F '\t' '$1 ~ /\.kind$/ && $6 == "MFMT" { sub(/\.kind$/, "", $1); print $1 }' out)
  name=$(awk -F '\t' -v entry="$image.name" '$1 == entry { gsub(/"/, "", $5); print $5 }' out)
  run "lab check 03" 0 "$lente" lab check 03-contenedor "$name"
  word=$("$lente" strings lab/files/03-album.larc | sed -n 's/.*\[\(.*\)\].*/\1/p')
  run "lab check 04" 0 "$lente" lab check 04-mensaje "$word"
  "$lente" info lab/files/06-caja.bin >out 2>&1
  state=$(awk '$1 == "protection" { print $2 }' out)
  run "lab check 06" 0 "$lente" lab check 06-limite "$state"
  run "lab check 06 again" 0 "$lente" lab check 06-limite "$state"
  has out "already solved" "the first answer is the one that counts"
  run "lab score" 0 "$lente" lab score
  has out "score: 80 of 120 points, 5 of 6 challenges solved" "score kept in the project"
  run "lab list after solving" 0 "$lente" lab list
  has out "[x] 01-firma" "solved challenges are marked"
  has out "[ ] 05-funcion" "the rest are not"

  # A broken challenge is reported, not half loaded.
  printf '.{ .title = 3 }\n' >lab/07-roto.zon
  run "lab with a broken challenge" 1 "$lente" lab list
  has err "the challenge '07-roto' is not valid" "broken challenge named"
  run "lab in an empty folder" 1 "$lente" lab list --lab files-only
  cd ..
fi

# ---- T-01: nothing above changed a single byte of the files that were analysed ----------
after=$(sha256sum target target-arm64 target.o image.mfmt secret.enc)
if [ "$before" = "$after" ]; then ok; else bad "T-01: a file changed while it was analysed"; fi

echo "$passed checks passed, $failed failed"
[ "$failed" -eq 0 ]
