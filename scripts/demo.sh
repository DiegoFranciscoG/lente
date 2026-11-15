#!/bin/sh
# A short tour of LENTE over the sample files shipped in the Docker image.
# Every file here was made for the project: nothing belongs to anyone else.
set -u

samples=${LENTE_SAMPLES:-/opt/lente/samples}
lab=${LENTE_LAB:-/opt/lente/lab}

step() {
  printf '\n==== %s\n\n' "$1"
}

step "1. What is this file? Type, hashes, entropy and protection"
lente info "$samples/album.larc"

step "2. Its structure, read by a map written in Lua: every field with its offset"
lente map "$samples/album.larc"

step "3. The same tree as JSON, the same bytes on every run"
lente map "$samples/tiles.mfmt" --format json-pretty

step "4. An ELF executable of our own, read by the ELF map"
lente map "$samples/sample-x86_64" --format paths | grep -E '^elf\.header\.' | cut -f1,2,4,5,6

step "5. One of its functions, disassembled read-only"
lente disasm "$samples/sample-x86_64" --origin own --name lente_sample_checksum

step "6. The interactive workshop, drawn here without a terminal"
lente open "$samples/sample-x86_64" --render 120x26 --keys "<down><right><down><down><right><down>"

step "7. Where LENTE stops: an encrypted file is identified, never opened"
lente info "$lab/files/06-caja.bin"
lente hex "$lab/files/06-caja.bin" || true

step "8. The practice lab"
lente lab list --lab "$lab"

printf '\nTry it on your own files:  docker run --rm -it -v "$PWD:/work" lente open <file>\n'
