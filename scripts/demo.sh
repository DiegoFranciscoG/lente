#!/bin/sh
# A short tour of LENTE over the sample files shipped in the Docker image.
# Every file here was made for the project: nothing belongs to anyone else.
# The headings follow the language of the tool (LENTE_LANG, then LANG).
set -u

samples=${LENTE_SAMPLES:-/opt/lente/samples}
lab=${LENTE_LAB:-/opt/lente/lab}

case "${LENTE_LANG:-${LANG:-en}}" in
  es*)
    t1="1. ¿Qué es este archivo? Tipo, hashes, entropía y protección"
    t2="2. Su estructura, leída por un mapa escrito en Lua: cada campo con su desplazamiento"
    t3="3. El mismo árbol en JSON: los mismos bytes en cada ejecución"
    t4="4. Un ejecutable ELF propio, leído por el mapa ELF"
    t5="5. Una de sus funciones, desensamblada en solo lectura"
    t6="6. El taller interactivo, dibujado aquí sin terminal"
    t7="7. Donde LENTE se detiene: un archivo cifrado se identifica, nunca se abre"
    t8="8. El laboratorio de práctica"
    last="Pruébalo con tus archivos:"
    file="<archivo>"
    ;;
  *)
    t1="1. What is this file? Type, hashes, entropy and protection"
    t2="2. Its structure, read by a map written in Lua: every field with its offset"
    t3="3. The same tree as JSON, the same bytes on every run"
    t4="4. An ELF executable of our own, read by the ELF map"
    t5="5. One of its functions, disassembled read-only"
    t6="6. The interactive workshop, drawn here without a terminal"
    t7="7. Where LENTE stops: an encrypted file is identified, never opened"
    t8="8. The practice lab"
    last="Try it on your own files:"
    file="<file>"
    ;;
esac

step() {
  printf '\n==== %s\n\n' "$1"
}

step "$t1"
lente info "$samples/album.larc"

step "$t2"
lente map "$samples/album.larc"

step "$t3"
lente map "$samples/tiles.mfmt" --format json-pretty

step "$t4"
lente map "$samples/sample-x86_64" --format paths | grep -E '^elf\.header\.' | cut -f1,2,4,5,6

step "$t5"
lente disasm "$samples/sample-x86_64" --origin own --name lente_sample_checksum

step "$t6"
lente open "$samples/sample-x86_64" --render 120x26 --keys "<down><right><down><down><right><down>"

step "$t7"
lente info "$lab/files/06-caja.bin"
lente hex "$lab/files/06-caja.bin" || true

step "$t8"
lente lab list --lab "$lab"

printf '\n%s  docker run --rm -it -v "$PWD:/work" lente open %s\n' "$last" "$file"
