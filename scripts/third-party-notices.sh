#!/bin/sh
# Writes THIRD-PARTY-NOTICES.md: the licenses of the code that ends up inside
# the lente binary and the C library. Run it again whenever a dependency in
# build.zig.zon or toolchain.env changes.
#
# usage: third-party-notices.sh <zig-pkg-dir> <zig-install-dir> > THIRD-PARTY-NOTICES.md
#
# The uucode package does not carry the licenses it refers to; licenses/uucode
# holds them, taken from the commit libvaxis pins.
set -eu

pkg=$1
zig=$2
here=$(cd "$(dirname "$0")/.." && pwd)

# The single package directory whose name starts with a prefix.
package() {
  found=$(find "$pkg" -mindepth 1 -maxdepth 1 -type d -name "$1*" | head -1)
  [ -n "$found" ] || { echo "package $1 not found in $pkg" >&2; exit 1; }
  printf '%s' "$found"
}

# The Lua and Capstone sources are fetched by URL: find them by a file of theirs.
lua=$(dirname "$(dirname "$(find "$pkg" -path '*/src/lua.h' | head -1)")")
capstone=$(dirname "$(find "$pkg" -maxdepth 2 -name 'LICENSE_LLVM.TXT' | head -1)")

section() {
  printf '\n## %s\n\n%s\n\n```text\n' "$1" "$2"
  cat
  printf '```\n'
}

cat <<'EOF'
# Avisos de licencias de terceros

El binario `lente` y la biblioteca `liblente.a` incluyen código de los proyectos
siguientes. Sus licencias piden conservar estos avisos en las copias que se
distribuyen. El código propio de LENTE es MIT (ver `LICENSE`).

Este archivo lo genera `scripts/third-party-notices.sh` a partir de las versiones
fijadas en `build.zig.zon` y `toolchain.env`.
EOF

section "Lua 5.5.1" "Intérprete de los mapas. Licencia MIT." <<EOF
$(sed -n '/^\* Copyright (C) 1994/,/^\*\*\*\*\*\*/p' "$lua/src/lua.h" | sed '/^\*\*\*/d; s/^\* \{0,1\}//')
EOF

section "ziglua" "Enlaces de Zig para la API C de Lua. Licencia MIT." <"$(package zlua)/license"

section "Capstone 5.0.9" "Desensamblador. Licencia BSD de 3 cláusulas." <"$capstone/LICENSE.TXT"

section "Capstone: código derivado de LLVM" "Partes de Capstone vienen de LLVM. Licencia University of Illinois/NCSA." <"$capstone/LICENSE_LLVM.TXT"

section "SQLite 3.54.1" "Base de datos de los proyectos. Dominio público: no exige aviso; se menciona por transparencia." <<'EOF'
The author disclaims copyright to this source code. In place of a legal notice,
here is a blessing:

   May you do good and not evil.
   May you find forgiveness for yourself and forgive others.
   May you share freely, never taking more than you give.
EOF

section "libvaxis" "Interfaz de terminal del taller. Licencia MIT." <"$(package vaxis)/LICENSE"

uucode=$(package uucode)
section "uucode" "Tablas Unicode que usa libvaxis. Licencia MIT." <"$uucode/LICENSE.md"
section "uucode: decodificador UTF-8 de Björn Höhrmann" "Licencia MIT." <"$here/licenses/uucode/LICENSE_Bjoern_Hoehrmann"
section "uucode: datos de Unicode" "Unicode License v3." <"$here/licenses/uucode/LICENSE_unicode"

section "Biblioteca estándar de Zig" "Partes de la biblioteca estándar quedan dentro del binario. Licencia MIT." <"$zig/LICENSE"

section "musl" "Solo en los binarios estáticos de las publicaciones (\`*-linux-musl\`). Licencia MIT." <"$zig/lib/libc/musl/COPYRIGHT"
