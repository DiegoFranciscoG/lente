# Investigación — LENTE

Taller de ingeniería inversa de formatos y binarios para Linux: núcleo en Zig, motor de mapas en Lua.

- **Fecha de consulta:** 12 de noviembre de 2026 para las secciones 2.1 a 2.8; 13 y 14 de noviembre de 2026 para la sección 2.9 (fases 2 a 8).
- **VERIFICADO** = el dato se leyó ese día en la fuente indicada.
- **SUPUESTO** = no pudo confirmarse en una fuente oficial; se lista en la sección 4 y no debe darse por cierto.

## 1. Resumen de hallazgos

1. **Zig va por la serie 0.17, no por la 0.15.** La última estable es la 0.17.1 (2 de noviembre de 2026). El ecosistema que necesita LENTE ya se movió: `ziglua` prueba su rama principal contra Zig 0.17.0, el paquete oficial `translate-c` exige 0.17 y `libvaxis` declara 0.17.0 como mínimo.
2. **`@cImport` ya no existe.** Se marcó obsoleto en 0.16 y se eliminó en 0.17. Las cabeceras C se traducen ahora con el paquete oficial `translate-c` desde `build.zig`.
3. **Lua 5.4 está cerrada.** La 5.4.9 (25 de agosto de 2026) es su última publicación; la versión vigente es Lua 5.5.1 (3 de agosto de 2026).
4. **Capstone estable es la 5.0.9**, no la 5.0.7. Las 5.0.8 y 5.0.9 llevan correcciones de seguridad. La 6.0 sigue en alfa (Alpha11).
5. **La base legal es más concreta de lo que decía el documento de partida.** El artículo 134 del Código de Ingenios nombra expresamente la ingeniería inversa sobre una copia legítimamente obtenida.
6. **Desde esta red, `lua.org` corta las conexiones que no vienen de un navegador.** El build usa el espejo de PUC-Rio y comprueba el SHA-256 que publica `lua.org`.

## 2. Fuentes

### 2.1 Lenguajes y dependencias

| ID | Fuente | URL | Dato o regla que sale de ahí | Estado |
|----|--------|-----|------------------------------|--------|
| F-01 | Zig, índice oficial de descargas | https://ziglang.org/download/index.json | Estables: 0.17.1 (2026-11-02), 0.17.0 (2026-10-01), 0.16.0 (2026-04-13), 0.15.2 (2025-10-11). SHA-256 de cada tarball. | VERIFICADO |
| F-02 | Zig 0.17.0, notas de versión | https://ziglang.org/download/0.17.0/release-notes.html | `@cImport` eliminado; `Step.TranslateC` obsoleto a favor del paquete `translate-c`; `zig build` separa configurador y ejecutor; el fuzzer integrado no cambió; lista cinco regresiones conocidas, ninguna de las cuales apareció en la prueba de humo; la hoja de ruta aún incluye "completar y estabilizar el lenguaje". | VERIFICADO |
| F-03 | Zig 0.16.0, notas de versión | https://ziglang.org/download/0.16.0/release-notes.html | E/S como interfaz (`std.Io`); `main(init: std.process.Init)`; `File.MemoryMap`; dependencias en `zig-pkg/` junto al `build.zig`; fuzzer con `std.testing.Smith`; `--test-timeout`. | VERIFICADO |
| F-04 | Lua, historial de versiones | https://www.lua.org/versions.html | Lua 5.5 se publicó el 22-dic-2025; la publicación vigente es 5.5.1 (03-ago-2026). La última de 5.4 es 5.4.9 (25-ago-2026) y no habrá más. Versiones distintas (5.4 → 5.5) no son compatibles a nivel binario. | VERIFICADO |
| F-05 | Lua, área de descargas | https://www.lua.org/ftp/ | `lua-5.5.1.tar.gz`, 398 643 bytes, SHA-256 `1c4b4068…73dce`. | VERIFICADO |
| F-06 | ziglua (enlaces de Lua para Zig) | https://github.com/natecraddock/ziglua | Licencia MIT. Soporta Lua 5.1 a 5.5; por defecto compila Lua 5.5 desde el código fuente. Su CI usa Zig 0.17.0. Sin etiqueta para 0.17: se fija por commit `89b445c9…` (2026-10-31). `Lua.init` recibe un `Allocator` de Zig, lo que permite limitar la memoria del intérprete. | VERIFICADO |
| F-07 | translate-c (paquete oficial de Zig) | https://codeberg.org/ziglang/translate-c | Sustituto de `@cImport`. Commit `38d8339d…` (2026-09-30), el mismo que usa ziglua; exige Zig ≥ 0.17.0-dev. | VERIFICADO |
| F-08 | Capstone, publicaciones | https://github.com/capstone-engine/capstone/releases | 5.0.9 (2026-05-28): correcciones de CVE retroportadas. 5.0.8 (2026-05-23): corrige CVE-2026-47143. 5.0.7 (2026-02-09): corrige CVE-2025-68114 y CVE-2025-67873. 6.0.0 sigue en Alpha11 (2026-09-21). Licencia BSD de 3 cláusulas (`LICENSE.TXT`). | VERIFICADO |
| F-09 | AFL++ | https://github.com/AFLplusplus/AFLplusplus | Última publicación v5.03c (2026-09-02). Herramienta externa: no se enlaza con LENTE. | VERIFICADO |
| F-10 | Debian, imágenes oficiales | https://hub.docker.com/_/debian | `debian:13.7-slim` (2026-11-05), digest `sha256:a72b4433…b6b2`. Sus repositorios instalan binutils 2.44, CMake 3.31.6 y GCC 14.2. | VERIFICADO |

### 2.2 Formatos binarios y análisis estático

| ID | Fuente | URL | Dato o regla que sale de ahí | Estado |
|----|--------|-----|------------------------------|--------|
| F-11 | System V gABI, cabecera ELF | https://gabi.xinuos.com/elf/02-eheader.html | `EI_CLASS` es el byte 4 (`ELFCLASS64` = 2); `EI_DATA` es el byte 5 (`ELFDATA2LSB` = 1); campos `e_machine`, `e_shoff`, `e_shentsize`, `e_shnum`. | VERIFICADO |
| F-12 | System V gABI, valores de máquina | https://gabi.xinuos.com/elf/a-emachine.html | `EM_X86_64` = 62; `EM_AARCH64` = 183. | VERIFICADO |
| F-13 | Linux man-pages, `elf(5)` | https://man7.org/linux/man-pages/man5/elf.5.html | Un ELF es una cabecera seguida de tabla de programa, tabla de secciones o ambas; `<elf.h>` define las estructuras. | VERIFICADO |
| F-14 | Linux man-pages, `mmap(2)` | https://man7.org/linux/man-pages/man2/mmap.2.html | `PROT_READ`: las páginas solo pueden leerse. `MAP_PRIVATE`: copia privada cuyos cambios no se trasladan al archivo. Base de la regla "el original nunca se toca". | VERIFICADO |
| F-15 | GNU binutils 2.44 (`readelf`, `objdump`) | https://sourceware.org/binutils/docs/binutils/ | Herramientas de referencia contra las que se valida el lector de ELF y el desensamblado. Usadas en la prueba de humo. | VERIFICADO (uso) |
| F-16 | C. E. Shannon, "A Mathematical Theory of Communication", Bell System Technical Journal, 1948 | https://doi.org/10.1002/j.1538-7305.1948.tb01338.x | Entropía H = −Σ pᵢ log₂ pᵢ; para bytes, entre 0 y 8 bits. | Referencia bibliográfica (el DOI resuelve; el texto no se releyó hoy) |

### 2.3 Caja de arena de Lua

| ID | Fuente | URL | Dato o regla que sale de ahí | Estado |
|----|--------|-----|------------------------------|--------|
| F-17 | Manual de referencia de Lua 5.5, `load` | https://www.lua.org/manual/5.5/manual.html#pdf-load | El modo `"t"` admite solo texto. Lua no valida los chunks binarios y uno malicioso puede tumbar el intérprete: los mapas se cargan siempre en modo texto. | VERIFICADO |
| F-18 | Manual de referencia de Lua 5.5, `lua_sethook` | https://www.lua.org/manual/5.5/manual.html#lua_sethook | El gancho de conteo se dispara cada *n* instrucciones, pero solo mientras se ejecuta una función Lua. No cubre el tiempo dentro de funciones C (por ejemplo `string.rep` o los patrones). | VERIFICADO |

### 2.4 Persistencia

| ID | Fuente | URL | Dato o regla que sale de ahí | Estado |
|----|--------|-----|------------------------------|--------|
| F-19 | SQLite, página principal y descargas | https://www.sqlite.org/download.html | Versión vigente 3.54.1 (2026-10-16); amalgama `sqlite-amalgamation-3540100.zip`. | VERIFICADO |
| F-20 | SQLite, dominio público | https://www.sqlite.org/copyright.html | Código y documentación en dominio público. | VERIFICADO |
| F-21 | SQLite, claves foráneas | https://www.sqlite.org/foreignkeys.html | Desactivadas por defecto; hay que ejecutar `PRAGMA foreign_keys = ON` en cada conexión. | VERIFICADO |
| F-22 | SQLite, tablas STRICT | https://www.sqlite.org/stricttables.html | Tipado estricto por tabla desde la 3.37.0 (2021-11-27). | VERIFICADO |

### 2.5 Interfaz de terminal y accesibilidad

| ID | Fuente | URL | Dato o regla que sale de ahí | Estado |
|----|--------|-----|------------------------------|--------|
| F-23 | libvaxis | https://github.com/rockorager/libvaxis | Biblioteca de TUI escrita en Zig, licencia MIT, manifiesto 0.6.0 con Zig mínimo 0.17.0, actividad el 2026-11-12. Su última etiqueta (v0.5.1) es de 2024: se fija por commit. | VERIFICADO |
| F-24 | notcurses | https://github.com/dankamongmen/notcurses | 3.0.17 (2025-10-28), escrita en C. | VERIFICADO |
| F-25 | FTXUI | https://github.com/ArthurSonzogni/FTXUI | v7.0.3 (2026-08-06), MIT, API en C++ (sin API en C). | VERIFICADO |
| F-26 | NO_COLOR | https://no-color.org/ | Si la variable `NO_COLOR` existe y no está vacía, el programa no debe añadir color ANSI. | VERIFICADO |
| F-27 | W3C, WCAG 2.2, criterio 1.4.3 | https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html | Contraste mínimo 4,5:1 para texto; el valor calculado no se redondea. | VERIFICADO |
| F-28 | W3C, WCAG 2.2, criterio 1.4.1 | https://www.w3.org/WAI/WCAG22/Understanding/use-of-color.html | El color no puede ser el único medio para transmitir información. | VERIFICADO |

### 2.6 Herramientas comparables

| ID | Fuente | URL | Dato o regla que sale de ahí | Estado |
|----|--------|-----|------------------------------|--------|
| F-29 | Kaitai Struct | https://kaitai.io/ | Lenguaje declarativo (`.ksy`) que se compila a parsers en varios lenguajes: requiere un paso de generación de código. | VERIFICADO |
| F-30 | ImHex, Pattern Language | https://docs.werwolv.net/pattern-language | Lenguaje propio de ImHex para analizar y visualizar datos binarios. | VERIFICADO |
| F-31 | rizin | https://rizin.re/ | Marco libre y de código abierto de ingeniería inversa, con enfoque Unix. | VERIFICADO |

### 2.7 Marco legal (Ecuador)

| ID | Fuente | URL | Dato o regla que sale de ahí | Estado |
|----|--------|-----|------------------------------|--------|
| F-32 | Código Orgánico de la Economía Social de los Conocimientos, Creatividad e Innovación (Registro Oficial Suplemento 899, 9-dic-2016), copia de WIPO Lex | https://www.wipo.int/wipolex/edocs/lexdocs/laws/es/ec/ec075es.pdf | **Art. 131**: el software se protege como obra literaria. **Art. 134**: actividades permitidas sin autorización sobre software de lícita circulación; el numeral 3 permite la ingeniería inversa sobre una copia legítimamente obtenida con el único propósito de lograr compatibilidad operativa entre programas o con fines de investigación y educativos; el numeral 4 permite probar, investigar o corregir el funcionamiento o la seguridad. **Arts. 127–130**: medidas tecnológicas; el 130 permite eludirlas solo a quien ejerce una limitación o excepción. **Art. 142**: define software de código abierto. | VERIFICADO sobre el texto de 2016 (ver S-01) |

### 2.8 Infraestructura gratuita

| ID | Fuente | URL | Dato o regla que sale de ahí | Estado |
|----|--------|-----|------------------------------|--------|
| F-33 | GitHub, facturación de Actions | https://docs.github.com/en/billing/concepts/product-billing/github-actions | Los runners estándar alojados por GitHub son gratuitos en repositorios públicos. | VERIFICADO |

### 2.9 Fuentes de las fases 2 a 8

| ID | Fuente | URL | Dato o regla que sale de ahí | Estado |
|----|--------|-----|------------------------------|--------|
| F-34 | W3C, PNG (tercera edición) | https://www.w3.org/TR/png-3/ | Firma `89 50 4E 47 0D 0A 1A 0A` (tabla de firmas). | VERIFICADO |
| F-35 | RFC 1952, formato gzip | https://www.rfc-editor.org/rfc/rfc1952.txt | `ID1 = 31`, `ID2 = 139`. | VERIFICADO |
| F-36 | PKWARE, APPNOTE.TXT (ZIP) | https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT | Firma de cabecera local `0x04034b50`. | VERIFICADO |
| F-37 | SQLite, formato de archivo | https://www.sqlite.org/fileformat.html | Cabecera `SQLite format 3\000`. | VERIFICADO |
| F-38 | OpenSSL, `apps/enc.c` | https://raw.githubusercontent.com/openssl/openssl/master/apps/enc.c | Los datos cifrados con sal empiezan por `Salted__`. | VERIFICADO |
| F-39 | cryptsetup, `lib/luks1/luks.h` | https://gitlab.com/cryptsetup/cryptsetup/-/raw/main/lib/luks1/luks.h | `LUKS_MAGIC {'L','U','K','S', 0xba, 0xbe}`. | VERIFICADO |
| F-40 | C2SP, especificación de age | https://raw.githubusercontent.com/C2SP/C2SP/main/age.md | Cabecera `age-encryption.org/v1`. | VERIFICADO |
| F-41 | RFC 9580, OpenPGP | https://www.rfc-editor.org/rfc/rfc9580.txt | Armadura `-----BEGIN PGP MESSAGE-----`. | VERIFICADO |
| F-42 | Ansible, cifrado de contenido con Vault | https://docs.ansible.com/ansible/latest/vault_guide/vault_encrypting_content.html | Cabecera `$ANSIBLE_VAULT;1.1;AES256`. | VERIFICADO |
| F-43 | SQLite, opciones de compilación | https://www.sqlite.org/compile.html | Opciones recomendadas usadas en el build (`SQLITE_DQS=0`, `SQLITE_DEFAULT_MEMSTATUS=0`, `SQLITE_OMIT_DEPRECATED`…). | VERIFICADO |
| F-44 | SQLite, descargas | https://www.sqlite.org/download.html | Amalgama 3.54.1, SHA3-256 `92281c86…8e30`; coincide con el archivo descargado. | VERIFICADO |
| F-45 | Debian, paquete kcov | `apt-cache policy kcov` sobre `debian:13.7-slim` | kcov `43+dfsg-1+b4` disponible en Debian 13. | VERIFICADO |
| F-46 | Prueba propia con kcov en Docker | — | kcov no lee la información de depuración del backend propio de Zig (0 líneas) y sí la de LLVM; dentro de Docker necesita `--security-opt seccomp=unconfined` (con solo `SYS_PTRACE` no arranca). | VERIFICADO por prueba |
| F-47 | GitHub, publicaciones de acciones | https://api.github.com/repos/actions/checkout/releases/latest y equivalentes | checkout v7.0.1 (`3d3c42e5…`), upload-artifact v7.0.2 (`cf430e03…`), action-gh-release v3.0.4 (`8a0cd651…`), fijadas por SHA de commit. | VERIFICADO |
| F-48 | gitleaks 8.30.1, sumas publicadas | https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_checksums.txt | SHA-256 del binario linux_x64: `551f6fc8…70eb`, el mismo de la plantilla. | VERIFICADO |
| F-49 | uucode, licencias en el commit que fija libvaxis | https://github.com/jacobsandlund/uucode/tree/1fb73433bba5d93366c57f23ff2e9d7939746500/licenses | MIT de Björn Höhrmann y Unicode License v3, copiadas en `licenses/uucode/` porque el paquete no las incluye. | VERIFICADO |
| F-50 | Lua 5.5.1, `src/lua.h` | https://www.tecgraf.puc-rio.br/lua/mirror/ftp/lua-5.5.1.tar.gz | Licencia MIT, "Copyright (C) 1994-2026 Lua.org, PUC-Rio". | VERIFICADO |

## 3. Reglas derivadas

| Regla | Enunciado | Fuente |
|-------|-----------|--------|
| R-01 | El archivo analizado se abre de solo lectura y se mapea sin permiso de escritura. | F-14, F-03 |
| R-02 | Todo objetivo registra un origen declarado: propio, software libre, formato público o con permiso. | F-32 (art. 134: "lícita circulación", "copia legítimamente obtenida") |
| R-03 | Si el objetivo está cifrado o protegido, el análisis se detiene. LENTE no elude medidas aunque el art. 130 lo permita en ciertos casos: es una decisión de diseño más estricta que la ley. | F-32 (arts. 127–130) |
| R-04 | Los mapas se cargan solo como texto, nunca como bytecode. | F-17 |
| R-05 | Límite de instrucciones con gancho de conteo **y** límite de memoria por asignador; las funciones C costosas no se exponen a los mapas. | F-18, F-06 |
| R-06 | Cada lectura del motor comprueba límites y los errores llevan el desplazamiento. | F-11, F-13 |
| R-07 | SQLite con `PRAGMA foreign_keys = ON` en cada conexión y tablas `STRICT`. | F-21, F-22 |
| R-08 | La interfaz respeta `NO_COLOR`, mantiene contraste ≥ 4,5:1 y nunca depende solo del color. | F-26, F-27, F-28 |
| R-09 | Dependencias fijadas por versión y verificadas por hash (SHA-256 o hash de paquete de Zig). | F-01, F-05, F-08 |
| R-10 | Los binarios analizados no se copian al repositorio: se referencian por ruta y SHA-256. | Documento de partida §8; F-32 (art. 131) |

## 4. Supuestos y pendientes

| ID | Supuesto | Qué falta para cerrarlo |
|----|----------|-------------------------|
| S-01 | Los artículos 127–134 del Código de Ingenios siguen vigentes sin cambios. | Se leyó el texto original de 2016 en una copia digitalizada de WIPO Lex. Hay reformas posteriores (una búsqueda apunta a una en junio de 2025) que no se revisaron. Confirmar contra el Registro Oficial y con un abogado antes de publicar `docs/legal.md`. |
| S-02 | La Ley Orgánica de Protección de Datos Personales exige minimización de datos. | No se consultó el texto de la ley en esta fase. El diseño ya minimiza (alias opcional, rutas relativas), pero la cita exacta queda para `docs/legal.md`. |
| S-03 | El espejo `www.tecgraf.puc-rio.br/lua/mirror/` es un espejo reconocido por lua.org. | No se pudo abrir la página de espejos. La integridad no depende de ello: el SHA-256 del archivo coincide con el que publica lua.org (F-05). |
| S-04 | ~~La licencia de notcurses y la de AFL++ son compatibles con el uso previsto.~~ | **Cerrado**: no se usa ninguna de las dos. La TUI usa libvaxis (MIT) y el fuzzing, el fuzzer integrado de Zig. |
| S-05 | El tarball de la etiqueta 5.0.9 de Capstone corresponde a la publicación oficial. | GitHub no publica sumas para los archivos generados de cada etiqueta: se descargó del repositorio oficial y queda fijado por su hash de paquete en `build.zig.zon`. |

## 5. Diferencias con el documento de partida

| Tema | Documento de partida | Verificado hoy | Decisión propuesta |
|------|----------------------|----------------|--------------------|
| Zig | "0.15.x es la serie actual" | 0.17.1 es la última estable | Zig 0.17.1 |
| Lua | 5.4.8; "la rama 5.5 ya asoma" | 5.5.1 vigente; 5.4 cerrada en 5.4.9 | Lua 5.5.1 |
| Capstone | 5.0.7 | 5.0.9 con correcciones de seguridad | Capstone 5.0.9 |
| Enlace con C | No lo menciona | `@cImport` eliminado en 0.17 | Paquete oficial `translate-c` |
| TUI | notcurses o propia | libvaxis nativa en Zig y al día con 0.17 | libvaxis (ver `verificacion.md`) |
| Base legal | "contempla excepciones para interoperabilidad" (fuente: blog de un estudio jurídico) | Art. 134 num. 3 y 4, texto oficial | Citar el artículo; mantener la revisión por abogado |
| API de los mapas | Ejemplo en español (`lente.mapa`, `d:magico`, `d:cuando`) | Regla del proyecto: código en inglés | API en inglés (`lente.map`, `d:magic`, `d:when`); documentación en español |
| Fuzzing | AFL++ o libFuzzer | El fuzzer integrado de Zig funciona con este montaje (con el backend LLVM) | Fuzzer integrado: sin herramientas externas |
| Detección de tipo | libmagic opcional | Una tabla de firmas basta para los formatos del proyecto | Tabla propia en `src/core/magic.zon`, con las fuentes F-34 a F-37; sin dependencia del sistema |
| Formatos de ejemplo | "imagen simple, contenedor, ELF" | — | MFMT y LARC, inventados para el proyecto, y ELF |
