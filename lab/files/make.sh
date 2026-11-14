#!/bin/sh
# Builds the data files of the practice lab. Every one of them is synthetic
# and made for the lab: nothing here comes from anyone else's software.
# The output is always the same, byte for byte.
set -eu
cd "$(dirname "$0")"

# One byte, from its value.
byte() { printf "\\$(printf '%03o' "$1")"; }
u16le() { byte $(($1 & 255)); byte $((($1 >> 8) & 255)); }
u32le() { u16le $(($1 & 65535)); u16le $((($1 >> 16) & 65535)); }

# <count> bytes of a simple pattern, so the pixels are not all equal.
pattern() {
  i=0
  while [ "$i" -lt "$1" ]; do
    byte $(((i * $2 + 17) % 256))
    i=$((i + 1))
  done
}

# An MFMT image: version, width, height and (version 2) channels.
mfmt() {
  printf 'MFMT'
  u16le "$1"
  u32le "$2"
  u32le "$3"
  if [ "$1" -ge 2 ]; then
    byte "$4"
    pattern $(($2 * $3 * $4)) 7
  else
    pattern $(($2 * $3)) 13
  fi
}

# 01: an image with no extension to give its format away.
mfmt 1 4 3 >01-desconocido

# 02: an image whose size has to be read from its header.
mfmt 2 12 7 3 >02-mosaico.mfmt

# 03: an archive with three entries, one of them an image.
printf 'Lista: pan, leche y cafe.\n' >notas.tmp
mfmt 1 2 2 >atardecer.tmp
printf 'Hecho para el laboratorio de LENTE [lupa]\n' >creditos.tmp
{
  printf 'LARC'
  byte 1
  byte 0
  u16le 3
  offset=$((8 + (1 + 5 + 9) + (1 + 9 + 9) + (1 + 8 + 9)))
  for entry in notas:0 atardecer:1 creditos:0; do
    name=${entry%%:*}
    kind=${entry##*:}
    size=$(wc -c <"$name.tmp")
    byte ${#name}
    printf '%s' "$name"
    byte "$kind"
    u32le "$offset"
    u32le "$size"
    offset=$((offset + size))
  done
  cat notas.tmp atardecer.tmp creditos.tmp
} >03-album.larc
rm -f notas.tmp atardecer.tmp creditos.tmp

# 06: what `openssl enc` writes, a salt header and then ciphertext. The
# ciphertext is a fixed pattern: there is nothing to decrypt.
{
  printf 'Salted__'
  pattern 8 29
  pattern 48 101
} >06-caja.bin
