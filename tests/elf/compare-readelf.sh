#!/bin/sh
# T-05: the ELF map must agree with readelf.
#
# For every sample binary, both views are reduced to the same plain lines
# (header fields, segments, sections, symbols, needed libraries) and compared
# with diff. Names of processor-specific types are replaced by "-" on both
# sides: the map only labels the generic ones.
#
# usage: compare-readelf.sh <lente> <elf-file>...
set -eu

lente=$1
shift

if [ -n "${READELF:-}" ]; then
  readelf=$READELF
elif command -v readelf >/dev/null 2>&1; then
  readelf=readelf
else
  readelf=x86_64-linux-gnu-readelf
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Shared by both sides: hexadecimal to decimal, and the names both know.
common='
function hex2dec(text,    i, digit, value) {
  sub(/^0[xX]/, "", text)
  value = 0
  for (i = 1; i <= length(text); i++) {
    digit = index("0123456789abcdef", tolower(substr(text, i, 1))) - 1
    if (digit < 0) return -1
    value = value * 16 + digit
  }
  return value
}
function known(name, list) {
  return index(" " list " ", " " name " ") > 0 ? name : "-"
}
function segment_type(name) {
  return known(name, "NULL LOAD DYNAMIC INTERP NOTE SHLIB PHDR TLS GNU_EH_FRAME GNU_STACK GNU_RELRO GNU_PROPERTY")
}
function section_type(name) {
  return known(name, "NULL PROGBITS SYMTAB STRTAB RELA HASH DYNAMIC NOTE NOBITS REL SHLIB DYNSYM INIT_ARRAY FINI_ARRAY PREINIT_ARRAY GROUP SYMTAB_SHNDX GNU_HASH VERDEF VERNEED VERSYM")
}
function symbol_type(name) {
  return known(name, "NOTYPE OBJECT FUNC SECTION FILE COMMON TLS")
}
function symbol_bind(name) {
  return known(name, "LOCAL GLOBAL WEAK")
}
'

# What the map says, from `lente map --format paths` (tab separated:
# path, offset, length, type, value, label).
ours() {
  "$lente" map "$1" --map elf --format paths | awk -F '\t' "$common"'
  function unquote(text) { return substr(text, 2, length(text) - 2) }
  function split_path(prefix,    rest, close_at) {
    # "prefix[12].field" -> item = 12, field = "field"
    rest = substr($1, length(prefix) + 2)
    close_at = index(rest, "]")
    item = substr(rest, 1, close_at - 1) + 0
    field = substr(rest, close_at + 2)
  }
  $1 == "elf.header.e_ident.class" { print "header class", $6 }
  $1 == "elf.header.e_type" { print "header type", $6 }
  $1 == "elf.header.e_machine" { print "header machine", $5 }
  $1 == "elf.header.e_entry" { print "header entry", $5 }
  $1 == "elf.header.e_phoff" { print "header phoff", $5 }
  $1 == "elf.header.e_shoff" { print "header shoff", $5 }
  $1 == "elf.header.e_flags" { print "header flags", $5 }
  $1 == "elf.header.e_ehsize" { print "header ehsize", $5 }
  $1 == "elf.header.e_phentsize" { print "header phentsize", $5 }
  $1 == "elf.header.e_phnum" { print "header phnum", $5 }
  $1 == "elf.header.e_shentsize" { print "header shentsize", $5 }
  $1 == "elf.header.e_shnum" { print "header shnum", $5 }
  $1 == "elf.header.e_shstrndx" { print "header shstrndx", $5 }
  $1 == "elf.interpreter" { print "interp", unquote($5) }

  index($1, "elf.program_headers[") == 1 {
    split_path("elf.program_headers")
    segment[item, field] = $5
    if (field == "p_type") segment_label[item] = $6
    if (item + 1 > segments) segments = item + 1
  }
  index($1, "elf.section_headers[") == 1 {
    split_path("elf.section_headers")
    section[item, field] = (field == "name") ? unquote($5) : $5
    if (field == "sh_type") section_label[item] = $6
    if (item + 1 > sections) sections = item + 1
  }
  index($1, "elf.symbols.") == 1 {
    table = substr($1, 13, index($1, "[") - 13)
    split_path("elf.symbols." table)
    if (!(table in table_size)) { table_order[++tables] = table; table_size[table] = 0 }
    symbol[table, item, field] = (field == "name") ? unquote($5) : $5
    if (field == "st_info") symbol_label[table, item] = $6
    if (item + 1 > table_size[table]) table_size[table] = item + 1
  }
  index($1, "elf.dynamic[") == 1 {
    split_path("elf.dynamic")
    if (field == "d_tag") tag[item] = $6
    if (field == "string" && tag[item] == "NEEDED") print "needed", unquote($5)
  }

  END {
    for (i = 0; i < segments; i++) {
      print "segment", i, segment_type(segment_label[i]), segment[i, "p_offset"], segment[i, "p_vaddr"], \
        segment[i, "p_paddr"], segment[i, "p_filesz"], segment[i, "p_memsz"], segment[i, "p_flags"], segment[i, "p_align"]
    }
    for (i = 1; i < sections; i++) {
      print "section", i, section[i, "name"], section_type(section_label[i]), section[i, "sh_addr"], \
        section[i, "sh_offset"], section[i, "sh_size"], section[i, "sh_entsize"]
    }
    for (t = 1; t <= tables; t++) {
      table = table_order[t]
      for (i = 0; i < table_size[table]; i++) {
        split(symbol_label[table, i], parts, " ")
        name = ((table, i, "name") in symbol) ? symbol[table, i, "name"] : "-"
        if (parts[2] == "SECTION") name = "-"
        print "symbol", table, i, symbol[table, i, "st_value"], symbol[table, i, "st_size"], \
          symbol_type(parts[2]), symbol_bind(parts[1]), name
      }
    }
  }' | sort
}

# What readelf says about the same file.
theirs() {
  {
    "$readelf" -hW "$1" | awk "$common"'
      /Class:/ { print "header class", $2 }
      /^ +Type:/ { print "header type", $2 }
      /Machine:/ {
        machine = 0
        if (index($0, "X86-64")) machine = 62
        else if (index($0, "AArch64")) machine = 183
        else if (index($0, "S/390")) machine = 22
        else if (index($0, "MIPS")) machine = 8
        else if (index($0, "ARM")) machine = 40
        print "header machine", machine
      }
      /Entry point address:/ { print "header entry", hex2dec($4) }
      /Start of program headers:/ { print "header phoff", $5 }
      /Start of section headers:/ { print "header shoff", $5 }
      /^ +Flags:/ { flags = $2; sub(/,$/, "", flags); print "header flags", hex2dec(flags) }
      /Size of this header:/ { print "header ehsize", $5 }
      /Size of program headers:/ { print "header phentsize", $5 }
      /Number of program headers:/ { print "header phnum", $5 }
      /Size of section headers:/ { print "header shentsize", $5 }
      /Number of section headers:/ { print "header shnum", $5 }
      /Section header string table index:/ { print "header shstrndx", $6 }'

    "$readelf" -lW "$1" | awk "$common"'
      /Requesting program interpreter:/ {
        name = $0
        sub(/.*interpreter: /, "", name)
        sub(/\].*/, "", name)
        print "interp", name
        next
      }
      /^Program Headers:/ { inside = 1; count = 0; next }
      inside && /^ +Type / { next }
      inside && NF == 0 { inside = 0 }
      inside {
        flags = 0
        for (i = 7; i < NF; i++) {
          if (index($i, "R")) flags += 4
          if (index($i, "W")) flags += 2
          if (index($i, "E")) flags += 1
        }
        print "segment", count++, segment_type($1), hex2dec($2), hex2dec($3), hex2dec($4), hex2dec($5), hex2dec($6), flags, hex2dec($NF)
      }'

    "$readelf" -SW "$1" | awk "$common"'
      /^ +\[ *[0-9]+\]/ {
        line = $0
        number = line
        sub(/^ +\[ */, "", number)
        sub(/\].*/, "", number)
        sub(/^[^]]*\] */, "", line)
        if (number + 0 == 0) next
        split(line, f, " ")
        print "section", number + 0, f[1], section_type(f[2]), hex2dec(f[3]), hex2dec(f[4]), hex2dec(f[5]), hex2dec(f[6])
      }'

    "$readelf" -sW --sym-base=10 "$1" | awk "$common"'
      /^Symbol table / { table = $3; gsub(/\047/, "", table); sub(/^\./, "", table); next }
      /^ +[0-9]+:/ {
        number = $1
        sub(/:/, "", number)
        # The name follows the section index, wherever extra flags push it.
        name = "-"
        for (i = 7; i <= NF; i++) {
          if ($i ~ /^(UND|ABS|COM|[0-9]+)$/) {
            if (i < NF) name = $(i + 1)
            break
          }
        }
        sub(/@.*/, "", name)
        # readelf shows the name of the section for unnamed section symbols;
        # the file itself stores no name there, so it is left out on both sides.
        if (name == "" || $4 == "SECTION") name = "-"
        print "symbol", table, number + 0, hex2dec($2), $3 + 0, symbol_type($4), symbol_bind($5), name
      }'

    "$readelf" -dW "$1" 2>/dev/null | awk '
      /\(NEEDED\)/ {
        name = $0
        sub(/.*\[/, "", name)
        sub(/\].*/, "", name)
        print "needed", name
      }'
  } | sort
}

status=0
for file in "$@"; do
  name=$(basename "$file")
  ours "$file" >"$work/ours"
  theirs "$file" >"$work/theirs"
  if diff -u "$work/theirs" "$work/ours" >"$work/diff"; then
    echo "ok   $name: $(wc -l <"$work/ours") values agree with readelf"
  else
    echo "FAIL $name: the map and readelf disagree (- readelf, + lente)" >&2
    head -40 "$work/diff" >&2
    status=1
  fi
done

if [ "$status" -eq 0 ]; then
  echo "T-05 PASS"
fi
exit "$status"
