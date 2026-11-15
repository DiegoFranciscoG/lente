# Verificación — Fase 1

- **Fecha:** 12 de noviembre de 2026.
- **Entorno:** Windows 11 con Docker Desktop 29.5.3 (motor Linux x86-64, 8 CPU, 8 GB). El equipo no tiene Zig, Lua ni compilador de C instalados: todo se compila y se ejecuta dentro de contenedores Linux.
- **Fuentes:** los identificadores F-xx remiten a [`investigacion.md`](investigacion.md).

> **Estado posterior (fases 2 a 8).** Este documento es el registro de la fase 1 y se conserva como tal. Desde entonces: la prueba de humo de `smoke/` se retiró, porque todas sus comprobaciones viven en la batería principal (`zig build test`, `elf-check`, `cli-check`); sigue en el historial, en el commit `7e19933`. Las versiones fijadas están ahora en [`toolchain.env`](../toolchain.env) y [`build.zig.zon`](../build.zig.zon). libvaxis quedó verificada (sección c) y las decisiones de la sección e se aplicaron.

## a) Versiones exactas

| Componente | Versión | Publicada | Cómo queda fijada | Fuente |
|------------|---------|-----------|-------------------|--------|
| Zig | 0.17.1 | 2026-11-02 | SHA-256 del tarball oficial (x86-64 y aarch64) | F-01 |
| Lua | 5.5.1 | 2026-08-03 | SHA-256 publicado por lua.org y hash de paquete de Zig | F-04, F-05 |
| ziglua (paquete `zlua`) | commit `89b445c9` | 2026-10-31 | URL con commit y hash de paquete en `build.zig.zon` | F-06 |
| translate-c | commit `38d8339d` | 2026-09-30 | URL con commit y hash de paquete en `build.zig.zon` | F-07 |
| Capstone | 5.0.9 | 2026-05-28 | SHA-256 del tarball de la etiqueta | F-08 |
| Imagen base | `debian:13.7-slim` | 2026-11-05 | Digest SHA-256 | F-10 |
| SQLite (se integra en F7) | 3.54.1 | 2026-10-16 | Pendiente | F-19 |
| libvaxis (se integra en F7) | commit `25b4bd73` | Rama principal al 2026-11-12 | Commit y hash de paquete en `build.zig.zon` | F-23 |

En la fase 1 los valores vivían en `smoke/Dockerfile` y `smoke/build.zig.zon`; hoy viven en [`toolchain.env`](../toolchain.env) y [`build.zig.zon`](../build.zig.zon).

**Por qué 0.17.1 y no la 0.15.x del documento de partida.** Es la última estable, y además las tres dependencias de Zig que necesita LENTE ya exigen la serie 0.17. Quedarse en 0.15 obligaría a usar ramas congeladas de ziglua y una API de C (`@cImport`) que ya fue eliminada.

**Por qué Lua 5.5.1 y no 5.4.** La serie 5.4 terminó en la 5.4.9 y no recibirá más correcciones. ziglua compila 5.5 por defecto. Los mapas pueden seguir siendo compatibles con 5.4 si evitan la sintaxis nueva de 5.5 (declaraciones `global`).

## b) Prueba de humo

Vivía en `smoke/` (retirada en la fase 8; ver la nota del principio) y se ejecutaba con dos órdenes:

```bash
docker build -t lente-smoke:f1 smoke
docker run --rm lente-smoke:f1
```

### Qué hace

1. Compila un programa en Zig que incrusta Lua 5.5.1 (ziglua) y enlaza Capstone 5.0.9 de forma estática.
2. Crea un estado de Lua restringido: solo abre `base`, `string`, `table`, `math` y `utf8`, y elimina `load`, `loadfile`, `dofile`, `require`, `print`, `warn`, `collectgarbage` y `string.dump`.
3. Ejecuta `sandbox_check.lua`, que intenta doce vías de escape (`io.open`, `io.popen`, `os.getenv`, `os.execute`, `os.remove`, `require`, `package.loadlib`, `dofile`, `loadfile`, `load`, `debug.getregistry`, `collectgarbage`) y además hace un cálculo trivial con un dato que le pasa el anfitrión.
4. Ejecuta `runaway.lua`, un bucle infinito, y comprueba que el presupuesto de instrucciones lo aborta.
5. Compila en el propio repositorio un binario de ejemplo ([`samples/checksum.c`](../samples/checksum.c)) para x86-64 y para aarch64, lo abre de solo lectura, lo mapea sin permiso de escritura, localiza la función `lente_sample_checksum` en la tabla de símbolos y la desensambla con Capstone.
6. Contrasta el resultado con GNU binutils 2.44: dirección y tamaño del símbolo contra `readelf`, y fronteras de instrucción contra `objdump`.
7. Calcula el SHA-256 de los binarios de ejemplo antes y después del análisis.

Antes de eso, la construcción ejecuta las pruebas unitarias del lector mínimo de ELF y una sesión corta del fuzzer integrado de Zig.

### Salida real (construcción limpia, sin caché: 5 min 16 s)

```text
Build Summary: 3/3 steps succeeded; 5/5 tests passed

======= FUZZING REPORT =======
Runs: 0 -> 50020
Unique runs: 0 -> 20
Coverage: 0/9624 -> 48/9624 (0.50%)
```

```text
== versions
zig      0.17.1
lua      Lua 5.5 (release 5.5.1)
capstone 5.0.9
== lua sandbox
ok   forbidden globals are absent (11 checked)
ok   script ran: sum=376, forbidden capabilities reachable=0
ok   runaway script aborted: instruction budget exceeded
== disassembly: sample-x86_64
# symbol=lente_sample_checksum arch=x86_64 value=0000000001001510 size=36
1001510 1 push rbp
1001511 3 mov rbp, rsp
1001514 2 xor eax, eax
1001516 3 test rsi, rsi
1001519 2 je 0x1001532
100151b 2 xor ecx, ecx
100151d 2 mov edx, eax
100151f 3 shl edx, 5
1001522 2 sub edx, eax
1001524 4 movzx eax, byte ptr [rdi + rcx]
1001528 2 add eax, edx
100152a 3 inc rcx
100152d 3 cmp rsi, rcx
1001530 2 jne 0x100151d
1001532 1 pop rbp
1001533 1 ret
# instructions=16 bytes=36
ok   symbol value and size match readelf (0000000001001510 36)
ok   16 instruction boundaries match objdump
== disassembly: sample-aarch64
# symbol=lente_sample_checksum arch=aarch64 value=0000000001010524 size=36
1010524 4 mov w8, wzr
1010528 4 cbz x1, #0x1010540
101052c 4 ldrb w9, [x0], #1
1010530 4 subs x1, x1, #1
1010534 4 sub w9, w9, w8
1010538 4 add w8, w9, w8, lsl #5
101053c 4 b.ne #0x101052c
1010540 4 mov w0, w8
1010544 4 ret
# instructions=9 bytes=36
ok   symbol value and size match readelf (0000000001010524 36)
ok   9 instruction boundaries match objdump
ok   sample binaries are byte-identical after analysis
RESULT: PASS
```

`sum=376` es la suma de los bytes de la cadena `LENTE` (4C 45 4E 54 45), que el anfitrión pasa al script y verifica al volver.

### Qué queda demostrado

| Prueba del plan | Lo que la prueba de humo adelanta | Lo que falta para darla por cumplida |
|-----------------|-----------------------------------|--------------------------------------|
| T-01 original intacto | Apertura de solo lectura, mapeo sin escritura y SHA-256 idéntico antes y después | Cubrir todas las operaciones del núcleo (F2) |
| T-02 caja de arena | Doce intentos de escape fallan; `io` y `os` nunca se abren; un bucle infinito se aborta | Entorno por lista blanca y límite de memoria (F3) |
| T-03 fuzzing | El fuzzer integrado funciona con este montaje: 50 020 ejecuciones sin fallos sobre el lector mínimo de ELF | Fuzzing del motor de mapas (F4) |
| T-05 ELF contra `readelf` | Dirección y tamaño de un símbolo coinciden en dos arquitecturas | Cabeceras, secciones, segmentos y bibliotecas (F5) |
| T-08 desensamblado sin escritura | El archivo se mapea con `write = false`; no hay ruta de escritura | Prueba que lo verifique de forma automática (F6) |

### Incidencias encontradas

1. **`lua.org` no responde a clientes de línea de comandos desde esta red** (corta la conexión por HTTP y por HTTPS; en el navegador abre). El build descarga `lua-5.5.1.tar.gz` del espejo de PUC-Rio, comprueba el SHA-256 que publica lua.org y lo registra en la caché de paquetes de Zig, de modo que la compilación no necesita llegar a lua.org.
2. **`zig fetch <tarball>` en 0.17.1 guarda en la caché un archivo que luego no pasa su propia comprobación de hash** (conserva el directorio raíz del tarball). Solución aplicada: desempaquetar y hacer `zig fetch <directorio>`, comprobando que el hash resultante es el que declara ziglua.
3. **El fuzzer integrado necesita el backend LLVM.** En modo Debug sobre x86-64 falla con `corrupted coverage file … pcs_len was zero`; con `-Doptimize=ReleaseSafe` funciona.
4. **El traductor de cabeceras no hereda `--search-prefix`.** La ruta de inclusión de Capstone se pasa de forma explícita (`-Dcapstone=<prefijo>`).

## c) Biblioteca de TUI

| Opción | Lenguaje | Estado (F-23 a F-25) | A favor | En contra |
|--------|----------|----------------------|---------|-----------|
| **libvaxis** | Zig | Activa; manifiesto con Zig mínimo 0.17.0; MIT | Sin dependencias de sistema ni terminfo; se compila con el resto del proyecto; binario estático; color verdadero, ratón y teclado moderno | Sin publicaciones etiquetadas recientes: se fija por commit; API todavía cambiante |
| notcurses | C | 3.0.17 (oct-2025) | Muy completa | Dependencias de sistema; complica el binario estático y la compilación cruzada |
| ncurses | C | Estable | Disponible en todas partes | API basada en macros, incómoda de traducir; depende de terminfo |
| FTXUI | C++ | v7.0.3 | Moderna y limpia | Solo API en C++: habría que escribir una capa en C para usarla desde Zig |
| TUI propia | Zig | — | Control total, cero dependencias | Entrada de teclado, redimensionado y ancho de Unicode consumen horas que el plan no tiene |

**Decisión propuesta: libvaxis, fijada por commit y detrás de una interfaz interna (`src/tui/terminal.zig`)** para que el resto del taller no dependa de ella. FTXUI y ncurses serían la elección natural si el núcleo fuese C o C++ (plan B).

**Actualización (fase 7): verificada.** Un programa propio compiló contra el módulo con Zig 0.17.1 y el taller completo funciona: 23 pruebas comparan sus fotogramas como texto y `cli-check` lo abre en una pseudo-terminal real, comprueba que dibuja y que restaura la pantalla al salir. El plan B no hizo falta.

**Estado de la verificación en la fase 1: parcial.** Con Zig 0.17.1, las pruebas unitarias de libvaxis pasan (249 correctas y 3 omitidas en un conjunto, 19 en otro). En esa misma ejecución, uno de los ejemplos de su API en C (`example-c-tty`) no compiló; la causa no se investigó y LENTE no usa esa API. No se llegó a compilar un programa propio contra el módulo. Por eso la primera tarea de la fase de TUI es compilar un esqueleto mínimo; si falla, se pasa a un backend propio reducido (secuencias ANSI y modo crudo de termios).

## d) Riesgos

| # | Riesgo | Mitigación |
|---|--------|------------|
| 1 | **Zig aún no es 1.0.** Las dos últimas series rompieron algo: E/S (0.16), enlace con C (0.16 y 0.17), sistema de build (0.17). | Versión fijada por hash en Docker y en CI, y `minimum_zig_version` en el manifiesto. No se actualiza durante el desarrollo. El uso de `std.Io` y de la API de build se concentra en pocos módulos. Procedimiento de actualización: leer las notas de versión, subir la versión en una rama, `zig build test`, corregir. |
| 2 | **Dependencias de Zig sin versiones etiquetadas** (ziglua y libvaxis siguen la rama principal). | Fijadas por commit y hash de contenido. ziglua es una capa fina: si se rompe, se llama a la API C de Lua con `translate-c`. |
| 3 | **Entradas no confiables.** El motor lee archivos que pueden estar mal formados a propósito. | Toda lectura pasa por un punto que comprueba límites y usa aritmética con desbordamiento controlado. Los binarios se publican en `ReleaseSafe`, que conserva esas comprobaciones. Fuzzing con el fuzzer integrado de Zig; AFL++ como segunda opinión si hace falta. |
| 4 | **La caja de arena de Lua tiene un hueco conocido:** el gancho de conteo no se dispara dentro de funciones C (F-18). | Límite de memoria con un asignador con tope (ziglua acepta cualquier `Allocator`). Entorno por lista blanca: no se exponen `string.rep`, los patrones ni `math.random` (este último, además, rompería la reproducibilidad de T-11). Carga solo en modo texto (F-17). |
| 5 | **Archivos grandes.** | Memoria mapeada de solo lectura; desplazamientos de 64 bits. Los arreglos grandes se representan como un solo nodo perezoso, sin crear un hijo por elemento: sin eso T-12 (50 MB en 2 s) no es alcanzable. |
| 6 | **Capstone es código C que procesa bytes arbitrarios.** | Versión 5.0.9 con las correcciones de seguridad; solo se compilan x86 y ARM64; no se definen `skipdata` ni `vsnprintf` propios, que es el caso afectado por los CVE de 5.0.7. |
| 7 | **Desarrollo en Windows para un objetivo Linux.** | Todo se construye en Docker; finales de línea LF forzados con `.gitattributes`. |
| 8 | **Red:** lua.org inaccesible por línea de comandos desde esta red. | Espejo con verificación de SHA-256 (incidencia 1). |

### Plan B en C11

Se activa si un fallo de Zig o de una dependencia fijada bloquea más de cuatro horas sin alternativa.

| Pieza | Con Zig | Con C11 |
|-------|---------|---------|
| Núcleo de archivo | `std.Io.File.MemoryMap` | `open(O_RDONLY)` y `mmap(PROT_READ, MAP_PRIVATE)` |
| Lua | ziglua | API C oficial: `lua_newstate` con asignador con tope, `luaL_loadbufferx` en modo `"t"`, `lua_sethook` |
| Capstone | Cabeceras traducidas | API C nativa |
| SQLite | Amalgama enlazada | Amalgama enlazada |
| TUI | libvaxis | ncurses o notcurses |
| Build y pruebas | `zig build`, `zig build test` | CMake y CTest |
| Seguridad de memoria | Comprobaciones de `ReleaseSafe` | ASan y UBSan obligatorios en CI; AFL++ o libFuzzer |

**No cambia:** el formato y la API de los mapas `.lua`, el esquema SQLite, la CLI, el JSON exportado ni las doce pruebas. El diseño se conserva porque la frontera entre el núcleo y los mapas es la API de Lua, no el lenguaje del núcleo.

**Se pierde:** las comprobaciones de límites integradas (hay que sustituirlas por sanitizadores y más fuzzing) y la compilación cruzada inmediata.

## e) Decisiones que necesitaban confirmación (aplicadas en las fases 2 a 8)

1. Zig **0.17.1**, Lua **5.5.1** y Capstone **5.0.9** en lugar de las versiones del documento de partida.
2. API de los mapas en **inglés** (`lente.map`, `d:magic`, `d:when`, `d:array`), con la documentación en español.
3. TUI con **libvaxis**, con la salvedad de verificación parcial indicada arriba.
4. Logo e identidad visual: ver [`identidad-visual.md`](identidad-visual.md).
