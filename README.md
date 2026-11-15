# LENTE

![LENTE](assets/brand/banner.svg)

**Pon un archivo bajo la lente y mira su estructura.** Taller de ingeniería inversa de formatos y binarios para Linux: describes un formato en Lua y LENTE lo lee campo a campo, con el desplazamiento exacto de cada byte. Análisis estático y de solo lectura.

[![CI](https://github.com/DiegoFranciscoG/lente/actions/workflows/ci.yml/badge.svg)](https://github.com/DiegoFranciscoG/lente/actions/workflows/ci.yml)
![Zig](https://img.shields.io/badge/Zig-0.17.1-f7a41d) ![Lua](https://img.shields.io/badge/Lua-5.5.1-000080) ![Capstone](https://img.shields.io/badge/Capstone-5.0.9-3c6e8f) ![SQLite](https://img.shields.io/badge/SQLite-3.54.1-0f80cc)
![Cobertura](https://img.shields.io/badge/cobertura-96%25-2e7d32) ![Linux](https://img.shields.io/badge/Linux-x86__64%20%7C%20aarch64-333) [![Licencia MIT](https://img.shields.io/badge/Licencia-MIT-blue)](LICENSE)

**Demo:** `docker compose up --build` construye LENTE y hace un recorrido completo sobre los archivos de ejemplo. No hay demo web ni usuario de prueba: es una herramienta de terminal. Los binarios estáticos se publican en [GitHub Releases](https://github.com/DiegoFranciscoG/lente/releases).

![El taller: el árbol de campos de un ELF junto a sus bytes](docs/img/taller.svg)

<sub>Captura real, no una maqueta: la dibuja el propio taller con `lente open sample-x86_64 --render 122x30 --keys … --svg`. El campo seleccionado, `e_machine`, aparece marcado en el árbol (`»`) y entre corchetes en el volcado hexadecimal.</sub>

## Problema que resuelve

Todos los días se abren archivos cuyo contenido nadie documentó: el formato propietario que guarda una aplicación, el firmware de un aparato, un ejecutable. Entenderlos es ingeniería inversa, una habilidad central en seguridad defensiva e interoperabilidad. Las herramientas que existen son o muy pesadas y difíciles de extender (radare2, rizin) o se quedan en el editor hexadecimal. A Kaitai Struct le falta lógica: describe formatos en YAML y necesita generar código.

LENTE aporta la pieza que falta: un **motor de mapas embebible** en el que un formato se describe en Lua, un lenguaje real, y que corre en una caja de arena. Ese motor se usa desde la línea de comandos, desde un taller interactivo o como biblioteca dentro de otro programa.

## Funcionalidades

- **Núcleo de solo lectura**: abre el archivo en modo lectura y lo mapea sin permiso de escritura. Volcado hexadecimal, entropía por bloques, cadenas ASCII y UTF-16, búsqueda de bytes con comodines (`7F 45 ?? 46`), SHA-256, CRC-32 y detección del tipo por número mágico.
- **Motor de mapas en Lua**: campos, enteros y flotantes en ambos órdenes de bytes, cadenas, enumeraciones, banderas, arreglos de tamaño calculado, estructuras anidadas, condiciones y saltos. Un mapa puede incluir a otro. Cada campo recuerda de qué bytes salió y cada error apunta al desplazamiento y a la línea del mapa.
- **Caja de arena**: entorno por lista blanca, carga solo como texto, presupuesto de instrucciones, tope de memoria y límites de campos, profundidad y tamaño.
- **Tres mapas de ejemplo**: ELF (32 y 64 bits, ambos órdenes de bytes, validado contra `readelf`), una imagen (MFMT) y un contenedor que incluye imágenes (LARC).
- **Desensamblado de solo lectura** con Capstone para x86-64 y AArch64, de las funciones que el mapa ELF encuentra.
- **Taller interactivo** (`lente open`): árbol junto a los bytes, ir a un desplazamiento, anotar, ver código como instrucciones, gráfica de entropía, temas claro y oscuro, `NO_COLOR`.
- **Proyecto con SQLite**: objetivos identificados por su SHA-256 y su origen declarado, anotaciones, hallazgos (direcciones, formatos incrustados y zonas de alta entropía) y registro de cada mapa aplicado.
- **Biblioteca embebible**: `liblente.a` y `lente.h` (C), o el módulo de Zig. Devuelve el árbol como JSON reproducible.
- **Laboratorio de práctica**: seis retos sobre archivos sintéticos, con puntuación local.
- **Se detiene donde debe**: un archivo cifrado o protegido se identifica y no se abre.

<details>
<summary>Más capturas: desensamblado y un formato dentro de otro (tema claro)</summary>

![Desensamblado de solo lectura en el taller](docs/img/taller-codigo.svg)

![Un contenedor LARC con la imagen MFMT que incluye](docs/img/taller-contenedor.svg)

</details>

## Arquitectura

```mermaid
flowchart LR
  F[(Archivo<br/>solo lectura)] --> C[Núcleo<br/>src/core]
  M[Mapas .lua<br/>maps/] --> E
  C -- bytes --> E[Motor de mapas<br/>src/engine<br/>Lua en caja de arena]
  E -- árbol de campos --> CLI[lente<br/>src/cli]
  E -- árbol de campos --> T[Taller<br/>src/tui]
  E -- JSON --> L[liblente.a + lente.h]
  CLI --> D[Desensamblador<br/>src/disasm · Capstone]
  T --> D
  CLI --> DB[(lente.db<br/>src/db · SQLite)]
  T --> DB
```

| Módulo | Responsabilidad | Depende de |
|---|---|---|
| `src/core` | Cargar el archivo de solo lectura y sus vistas básicas | biblioteca estándar |
| `src/engine` | Ejecutar mapas en la caja de arena; árbol, JSON y vistas de texto | Lua (ziglua) |
| `src/disasm` | Desensamblar bytes de solo lectura | Capstone |
| `src/db` | Proyecto: migraciones, objetivos, anotaciones, hallazgos, laboratorio | SQLite |
| `src/tui` | Taller: modelo, vista sobre un lienzo de celdas y adaptador de terminal | libvaxis (solo `terminal.zig`) |
| `src/cli` | Órdenes, mensajes en español e inglés, códigos de salida | todos los anteriores |
| `src/capi.zig` | Interfaz C del motor | solo el motor |

El motor no depende de nada más: ni del núcleo, ni de la base de datos, ni del sistema de archivos. Recibe bytes y devuelve un árbol, y por eso se puede embeber.

## Stack y por qué

| Pieza | Tecnología | Motivo |
|---|---|---|
| Núcleo | Zig 0.17.1 | Control de memoria explícito, comprobaciones de límites en `ReleaseSafe`, compilación cruzada y enlace con C sin fricción. Fuzzer integrado. |
| Lenguaje de los mapas | Lua 5.5.1 (con ziglua) | Pequeño, embebible y conocido; un mapa puede calcular tamaños y validar, no solo declarar campos. |
| Desensamblado | Capstone 5.0.9 | Estándar de facto, licencia BSD. Se compilan solo x86 y AArch64. La 6.0 sigue en alfa. |
| Persistencia | SQLite 3.54.1 | Un archivo por proyecto, sin servidor. Tablas `STRICT`, claves foráneas y disparadores para las reglas. |
| Terminal | libvaxis | Escrita en Zig, sin terminfo ni dependencias de sistema; queda aislada detrás de un adaptador. |
| Calidad | `zig build test`, kcov, fuzzer de Zig | Pruebas, cobertura y fuzzing con la misma cadena de herramientas. |
| Entrega | Docker, GitHub Actions, GitHub Releases | Todo fijado por versión y hash; publicación gratuita de binarios estáticos. |

Las versiones y su verificación están en [docs/verificacion.md](docs/verificacion.md) y las fuentes, en [docs/investigacion.md](docs/investigacion.md).

## Modelo de datos

```mermaid
erDiagram
    ORIGIN_KIND ||--o{ TARGET : "clasifica"
    PROTECTION_STATE ||--o{ TARGET : "clasifica"
    TARGET ||--o{ ANNOTATION : "tiene"
    TARGET ||--o{ FINDING : "tiene"
    TARGET ||--o{ MAP_RUN : "se analiza con"
    FINDING_KIND ||--o{ FINDING : "clasifica"
    RUN_STATUS ||--o{ MAP_RUN : "clasifica"
    TARGET {
        TEXT sha256 UK
        TEXT origin FK
        TEXT protection FK
    }
    ANNOTATION {
        INTEGER byte_offset
        INTEGER byte_length
        TEXT label
    }
    MAP_RUN {
        TEXT map_sha256
        TEXT engine_version
        TEXT status FK
    }
    LAB_RESULT {
        TEXT challenge_id PK
        INTEGER points
    }
```

Un objetivo se identifica por su hash y nunca se copia al proyecto. Las reglas viven en el esquema: un objetivo cifrado no admite ejecuciones de mapas, una anotación no puede salirse del archivo y un archivo que cambia es otro objetivo. Detalle completo, con el origen de cada regla: [docs/modelo-datos.md](docs/modelo-datos.md).

## Cómo ejecutar en local

### Con Docker

```bash
docker compose up --build
```

Construye la imagen y hace un recorrido: tipo y hashes, árbol de un contenedor, JSON, un ELF, desensamblado, el taller, la detención ante un archivo cifrado y el laboratorio.

```bash
docker build -t lente .
```

```bash
docker run --rm -it -v "$PWD:/work" lente open <archivo>
```

Monta la carpeta actual en `/work`. Con `:ro` al final de `-v` queda de solo lectura, que es todo lo que LENTE necesita para analizar.

### Sin Docker (Linux x86_64 o aarch64)

```bash
sh scripts/install-zig.sh toolchain.env "$HOME/.local/zig"
```

```bash
export PATH="$HOME/.local/zig:$PATH"
```

```bash
sh scripts/seed-lua.sh toolchain.env
```

```bash
zig build -Doptimize=ReleaseSafe
```

```bash
./zig-out/bin/lente help
```

Los dos scripts descargan Zig 0.17.1 y Lua 5.5.1 y comprueban su SHA-256 antes de usarlos. El resto de dependencias las fija `build.zig.zon` por hash.

### Un vistazo rápido

```text
$ lente map samples/album.larc
larc                              struct   0x00000000 +65       5 campos
  magic                           magic    0x00000000 +4        "LARC"
  version                         u8       0x00000004 +1        1
  flags                           u8       0x00000005 +1        0
  entry_count                     u16le    0x00000006 +2        2
  entries                         array    0x00000008 +31       2 elementos
    [0]                           struct   0x00000008 +16       6 campos
      name_length                 u8       0x00000008 +1        6
      name                        string   0x00000009 +6        "readme"
      ...
```

## Variables de entorno

LENTE no usa secretos ni credenciales: no hay ninguna variable obligatoria. Ver [.env.example](.env.example).

| Variable | Descripción | Obligatoria |
|---|---|---|
| `LENTE_LANG` | Idioma de los mensajes: `es` o `en`. Si falta, se deduce de `LANG`. | No |
| `LENTE_THEME` | Tema del taller: `dark` (por defecto) o `light`. | No |
| `LENTE_AUTHOR` | Alias que firma las anotaciones. Nunca hace falta un nombre real. | No |
| `NO_COLOR` | Cualquier valor no vacío desactiva el color ([no-color.org](https://no-color.org)). | No |
| `LANG` / `LC_ALL` | Con UTF-8, el taller dibuja con caracteres de caja; sin él, solo ASCII. | No |

## API

### Línea de órdenes

| Orden | Qué hace |
|---|---|
| `lente info <archivo>` | Tipo, tamaño, SHA-256, CRC-32, entropía y protección |
| `lente hex <archivo>` | Volcado hexadecimal (`--offset`, `--length`, `--width`) |
| `lente entropy <archivo>` | Entropía por bloques (`--block`) |
| `lente strings <archivo>` | Cadenas ASCII y UTF-16 (`--min`, `--ascii`, `--utf16`) |
| `lente find <archivo> <patrón>` | Busca bytes con comodines, o texto con `--text` |
| `lente scan <archivo>` | Hallazgos: direcciones, formatos incrustados, alta entropía |
| `lente map <archivo>` | Aplica un mapa (`--map`, `--maps`, `--format tree\|paths\|json\|json-pretty`) |
| `lente maps` | Lista los mapas disponibles |
| `lente disasm <archivo> --origin own` | Código de un binario como instrucciones (`--name`, `--limit`) |
| `lente open <archivo>` | Taller interactivo; sin terminal con `--render 120x30 [--keys …] [--svg]` |
| `lente init`, `add`, `targets`, `note`, `notes` | Proyecto: objetivos y anotaciones en `lente.db` |
| `lente lab list\|show\|check\|score` | Laboratorio de práctica |

Códigos de salida: `0` correcto, `1` error de uso o de archivo, `2` el mapa no pudo describir todo el archivo, `3` el análisis se detuvo porque el objetivo está cifrado o protegido.

### Un mapa

```lua
lente.map("mfmt", { version = "1.0.0", description = "MFMT sample image" }, function(d)
  d:magic("MFMT")
  local version = d:u16le("version")
  d:check(version == 1 or version == 2, "unsupported MFMT version " .. version)
  d:u32le("width")
  d:u32le("height")
  local channels = 1
  d:when(version >= 2, function()
    channels = d:u8("channels")
  end)
  d:array("pixels", d.width * d.height * channels, "u8")
end)
```

Referencia completa de la API de mapas: [docs/mapas.md](docs/mapas.md).

### Biblioteca (C)

```c
lente_engine *engine = lente_engine_new(NULL);
lente_engine_load_map(engine, "mfmt.lua", source, source_length);
char *json = NULL;
lente_status status = lente_engine_parse_json(engine, "mfmt", data, data_length, &json, NULL);
/* ... */
lente_string_free(json);
lente_engine_free(engine);
```

Cabecera: [lib/include/lente.h](lib/include/lente.h). Programas mínimos en C y en Zig: [lib/examples](lib/examples). No hay API REST ni Swagger: no hay servidor.

## Tests y cobertura

```bash
zig build test
```

```bash
zig build elf-check cli-check lib-check perf
```

```bash
docker build --target test .
```

La última orden corre todo lo anterior, más una sesión de fuzzing, dentro de la imagen fijada. La cobertura se mide con `docker compose --profile checks run --rm coverage`.

| Prueba | Qué verifica | Dónde | Resultado |
|---|---|---|---|
| T-01 | El archivo analizado no cambia: modo lectura, mapeo sin escritura (comprobado en `/proc/self/maps`) y mismo SHA-256 y fecha de modificación después de todas las vistas | `tests/root.zig`, `cli-check` | ✔ |
| T-02 | Caja de arena: 17 intentos de escape fallan, bucle infinito y consumo de memoria abortados, bytecode rechazado | `src/engine/tests.zig`, `cli-check` | ✔ |
| T-03 | El fuzzing no provoca caídas, lecturas fuera de rango ni fugas | `zig build test --fuzz` | ✔ |
| T-04 | Cada campo apunta a su desplazamiento | `src/engine/tests.zig`, `tests/root.zig` | ✔ |
| T-05 | El mapa ELF coincide con `readelf` | `zig build elf-check` | ✔ 775 valores en 7 binarios |
| T-06 | Condiciones y arreglos dependientes de otros campos | `src/engine/tests.zig`, `tests/root.zig` | ✔ |
| T-07 | Un mapa incluye a otro | `src/engine/tests.zig`, `tests/root.zig` | ✔ |
| T-08 | El desensamblado no escribe nada y coincide con `objdump` | `tests/disasm.zig`, `cli-check` | ✔ |
| T-09 | Un objetivo cifrado o protegido detiene el análisis | motor, base de datos y `cli-check` | ✔ |
| T-10 | La biblioteca funciona sola en un programa mínimo | `zig build lib-check` | ✔ |
| T-11 | Mismo archivo y mapa, mismo JSON | `tests/root.zig`, `cli-check` | ✔ |
| T-12 | 50 MB con un mapa típico en menos de 2 s | `zig build perf` | ✔ 208 ms |

**Números de la última ejecución:** 158 pruebas unitarias y de integración, 234 comprobaciones de extremo a extremo de la línea de órdenes, cobertura de líneas del **97,1 % en el motor de mapas** (umbral 80 %) y del **96,7 % en todo `src/`** (umbral 70 %), medida con kcov sobre las pruebas y las comprobaciones de extremo a extremo. Para T-12, un contenedor de 50,3 MB con 200 005 campos se lee en 208 ms (mediana de tres, en Docker Desktop con 8 núcleos). Metodología: [docs/metodologia.md](docs/metodologia.md).

## Despliegue

LENTE es una herramienta local: no necesita servidor, base de datos externa ni cuenta en ningún servicio. Coste: cero.

| Canal | Qué se publica | Cómo |
|---|---|---|
| GitHub Releases | Binarios estáticos para Linux x86_64 y aarch64 (musl), con la biblioteca, la cabecera, los mapas, las licencias y `SHA256SUMS` | Al subir una etiqueta `v*`, [release.yml](.github/workflows/release.yml) prueba, compila y publica |
| Imagen Docker | La herramienta con los ejemplos y el laboratorio | `docker build -t lente .` (no se publica en ningún registro) |

GitHub Actions es gratuito para repositorios públicos.

## Seguridad aplicada

- **Solo lectura por construcción**: el archivo se abre en modo lectura, se mapea sin permiso de escritura y sus bytes solo circulan como `[]const u8`.
- **Caja de arena de Lua**: entorno por lista blanca (sin `io`, `os`, `package`, `debug`, `load`, `require`, patrones ni `string.rep`), carga solo como texto, presupuesto de instrucciones, tope de memoria por asignador y límites de campos, profundidad y tamaño. `tostring` y `string.format` no revelan direcciones.
- **Entradas hostiles**: toda lectura comprueba límites con aritmética sin desbordamiento; los binarios se publican en `ReleaseSafe`; el texto que viene del archivo se escapa antes de llegar a la terminal.
- **Ética en el código**: `disasm` exige declarar el origen del binario; los objetivos cifrados o protegidos se detienen en el núcleo, en el motor y en el esquema de la base de datos.
- **SQL**: sentencias preparadas con parámetros, nunca SQL construido con datos.
- **Privacidad**: sin datos personales; las rutas absolutas se reducen al nombre del archivo y el autor de una anotación es un alias opcional.
- **Cadena de suministro**: Zig, Lua, Capstone, SQLite, imagen base, gitleaks y acciones de GitHub fijados por versión y hash o SHA de commit.
- **CI**: gitleaks sobre todo el historial, permisos mínimos y contenedores sin root.

Política de reporte: [SECURITY.md](SECURITY.md).

## Decisiones técnicas

- **Lua y no un lenguaje propio ni YAML.** Un formato real necesita calcular tamaños y validar. Kaitai Struct resuelve esto con un compilador de YAML a código; LENTE interpreta Lua al momento, sin paso de generación.
- **Caja de arena por lista blanca.** Quitar funciones peligrosas una a una deja huecos: por ejemplo, `("x"):rep(n)` alcanza la biblioteca `string` a través de la metatabla de las cadenas. Se construye un entorno nuevo con lo permitido y se recortan las funciones que corren en C, donde el presupuesto de instrucciones no puede interrumpir.
- **Arreglos perezosos.** Un arreglo de 50 millones de bytes es un solo nodo, no 50 millones. Sin esto T-12 sería imposible y la memoria crecería con el archivo.
- **JSON determinista.** Orden fijo de claves, sin hora ni rutas del equipo y semilla fija en el estado de Lua: el mismo archivo da los mismos bytes, así que el resultado se puede comparar con `diff` o firmar.
- **Reglas en la base de datos.** Las restricciones críticas (objetivo protegido, rango dentro del archivo, identidad por hash) son `CHECK` y disparadores de SQLite, no solo código: valen aunque otro programa escriba en `lente.db`.
- **El taller dibuja sobre un lienzo de celdas.** Así se prueba sin terminal (23 pruebas comparan fotogramas como texto) y las capturas del README salen del mismo código. Solo `terminal.zig` conoce libvaxis.
- **Capstone y SQLite compilados desde sus fuentes.** No hay dependencia del sistema: los binarios son estáticos y reproducibles. De Capstone solo entran x86 y AArch64.
- **Cobertura con el backend LLVM.** kcov no lee la información de depuración del backend propio de Zig; las copias de cobertura se compilan con LLVM.

## Roadmap

- [ ] Mapas para formatos públicos frecuentes: PNG, ZIP, gzip y la cabecera de SQLite.
- [ ] Desensamblado de ARM de 32 bits y RISC-V.
- [ ] Exportar las anotaciones del proyecto a JSON.
- [ ] Revisión del resumen legal por un abogado antes de publicar (ver [docs/legal.md](docs/legal.md)).

## Fuentes de datos y licencias

- **Datos de prueba**: todos propios. Los binarios de ejemplo se compilan desde [samples/checksum.c](samples/checksum.c); MFMT y LARC son formatos inventados para el proyecto; los archivos del laboratorio los genera [lab/files/make.sh](lab/files/make.sh).
- **Especificaciones**: ELF según la System V gABI; firmas de PNG, ZIP, gzip, SQLite y de contenedores cifrados según sus documentos oficiales. Tabla completa, con fecha de consulta: [docs/investigacion.md](docs/investigacion.md).
- **Marco legal**: análisis estático sobre material propio, libre o con permiso; arts. 131 y 134 del Código de Ingenios del Ecuador. Resumen para revisión: [docs/legal.md](docs/legal.md). Este proyecto no es asesoría legal.
- **Licencias**: código y textos propios bajo MIT ([LICENSE](LICENSE)). Lua (MIT), ziglua (MIT), Capstone (BSD-3 y NCSA), SQLite (dominio público), libvaxis (MIT), uucode (MIT y Unicode v3) y la biblioteca estándar de Zig (MIT) van dentro del binario: [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

## Autor

**Diego Francisco Granda Zhingre** · [GitHub](https://github.com/DiegoFranciscoG) · [LinkedIn](https://www.linkedin.com/in/diego-francisco-g-61b793254/)
