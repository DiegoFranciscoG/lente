# Cómo escribir un mapa

Un **mapa** es un archivo `.lua` que describe un formato binario. LENTE lo ejecuta contra los bytes de un archivo y produce un árbol de campos: cada campo con su nombre, su tipo, su valor y los bytes exactos de los que salió.

Los tres mapas del repositorio son buenos puntos de partida, de menor a mayor: [`maps/mfmt.lua`](../maps/mfmt.lua) (una cabecera y un arreglo), [`maps/larc.lua`](../maps/larc.lua) (saltos, enumeraciones e inclusión de otro mapa) y [`maps/elf.lua`](../maps/elf.lua) (un formato real con dos clases y dos órdenes de bytes).

## 1. El primer mapa

```lua
lente.map("nota", { version = "1.0.0", description = "nota de ejemplo" }, function(d)
  d:magic("NOTA")                 -- 4 bytes que deben ser exactamente "NOTA"
  local length = d:u16le("length") -- entero de 16 bits, little-endian
  d:string("text", length)        -- tantos bytes de texto como diga length
end)
```

```bash
lente map archivo.nota --map nota.lua
```

```bash
lente map archivo.nota --map nota.lua --format paths
```

- `lente.map(nombre, [metadatos], función)` registra el mapa. El nombre usa minúsculas, dígitos y `_`, empieza por letra y tiene como máximo 32 caracteres. Los metadatos (`version`, `description`) son opcionales.
- La función recibe `d`, el **decodificador**: cada llamada lee en la posición actual, crea un campo y avanza.
- `--format paths` da una línea por valor (`ruta`, desplazamiento, longitud, tipo, valor, etiqueta) separada por tabuladores: es la vista más cómoda para comprobar un mapa mientras se escribe.

## 2. Leer campos

Todas las lecturas crean un campo con el nombre dado, avanzan el cursor y devuelven el valor.

| Llamada | Lee | Devuelve |
|---|---|---|
| `d:u8(n)`, `d:i8(n)` | 1 byte sin signo o con signo | entero |
| `d:u16le(n)`, `d:u16be(n)`, `d:i16le(n)`, `d:i16be(n)` | 2 bytes, little o big endian | entero |
| `d:u32le(n)` … `d:i32be(n)` | 4 bytes | entero |
| `d:u64le(n)` … `d:i64be(n)` | 8 bytes | entero (ver 2.1) |
| `d:f32le(n)`, `d:f32be(n)`, `d:f64le(n)`, `d:f64be(n)` | flotante IEEE 754 | número |
| `d:magic([n,] firma)` | los bytes de `firma`; si no coinciden, el análisis se detiene con `bad_magic` | — |
| `d:bytes(n, longitud)` | bytes sin interpretar | — |
| `d:string(n, longitud)` | texto de longitud fija | cadena |
| `d:cstring(n, [máximo])` | texto terminado en `\0`; el campo incluye el terminador, el valor no | cadena |
| `d:enum(n, tipo, etiquetas)` | un entero y su nombre en la tabla `etiquetas` | valor, etiqueta |
| `d:flags(n, tipo, bits)` | un entero y los nombres de los bits activos | valor |
| `d:code(n, longitud, arquitectura, [dirección])` | bytes de código para el desensamblador (`x86_64` o `aarch64`) | — |

`tipo` es el nombre de un tipo primitivo como texto: `"u8"`, `"u16le"`, `"i64be"`, `"f32le"`…

```lua
local KIND = { [0] = "RAW", [1] = "MFMT" }
local kind, label = d:enum("kind", "u8", KIND)        -- 1, "MFMT"
d:flags("p_flags", "u32le", { [1] = "X", [2] = "W", [4] = "R" })  -- etiqueta "X R"
d:label("texto libre")                               -- etiqueta el último campo leído
```

### 2.1 Enteros de 64 bits

Lua tiene enteros de 64 bits con signo. Un `u64` mayor que 2⁶³ − 1 llega a Lua como negativo (complemento a dos), igual que en `string.unpack`; el árbol guarda el valor sin signo correcto. Para comparar como sin signo usa `math.ult(a, b)`.

## 3. Estructura

| Llamada | Qué hace |
|---|---|
| `d:struct(n, function(d) … end)` | agrupa campos; devuelve una tabla con sus valores |
| `d:array(n, cuenta, "tipo")` | arreglo de primitivos: **un solo campo**, por grande que sea |
| `d:array(n, cuenta, function(d, i) … end)` | arreglo de elementos con campos propios; `i` empieza en 1 |
| `d:when(condición, function() … end)` | lee el bloque solo si se cumple la condición |
| `d:include(mapa, [n], [longitud])` | entrega los bytes siguientes a otro mapa |

```lua
local header = d:struct("header", function(d)
  d:u16le("width")
  d:u16le("height")
end)
d:array("pixels", header.width * header.height, "u8")
```

**Arreglos de primitivos.** `d:array(n, 50000000, "u8")` crea un único campo que describe los 50 millones de bytes: no se crea un nodo por elemento. Es lo que permite leer 50 MB en milisegundos.

**Inclusión.** Con `longitud`, el mapa incluido solo ve esos bytes y sus desplazamientos empiezan en cero; al terminar, el cursor queda justo detrás. En el árbol, los desplazamientos siempre son absolutos respecto del archivo.

```lua
d:at(offset, function()
  d:include("mfmt", "image", size)   -- maps/larc.lua
end)
```

## 4. Posición

| Llamada | Qué hace |
|---|---|
| `d:tell()` | posición actual |
| `d:size()` | tamaño de los datos visibles (todo el archivo, o la ventana de una inclusión) |
| `d:remaining()` | bytes que quedan |
| `d:seek(desplazamiento)` | va a una posición |
| `d:skip(cuenta)` | avanza |
| `d:at(desplazamiento, function() … end)` | lee en otra posición y vuelve; devuelve lo que devuelva el bloque |
| `d:peek("tipo", [desplazamiento])` | lee un valor sin crear campo ni mover el cursor |

Todas comprueban límites: ir o leer fuera de los datos detiene el análisis con `out_of_bounds` y el desplazamiento exacto.

## 5. Valores ya leídos

Cada valor leído se puede consultar por su nombre como `d.nombre`. Los bloques ven los valores de los bloques que los contienen, y `d:struct` y `d:array` devuelven tablas indexables:

```lua
d:u8("count")
d:array("items", d.count, function(d, i)
  d:u8("id")
  d:check(d.id == i, "ids out of order")
end)
d:check(d.items[2].id == 2)
```

Si el nombre de un campo coincide con el de un método (`d.size`, por ejemplo), usa `d:get("size")`.

## 6. Errores y protección

| Llamada | Efecto |
|---|---|
| `d:check(condición, [mensaje])` | si la condición es falsa, el análisis se detiene con ese mensaje |
| `d:fail(mensaje)` | se detiene siempre |
| `d:protected(motivo)` | declara el contenido cifrado o protegido: el análisis se detiene y LENTE no intenta nada más |
| `error(...)` | cualquier error de Lua también detiene el análisis |

Un análisis que se detiene no se pierde: el árbol conserva lo que se leyó antes y el resultado indica el desplazamiento, el motivo y la línea del mapa.

| Estado | Significado | Código de salida |
|---|---|---|
| `ok` | el mapa describió todo | 0 |
| `partial` | se detuvo; los campos anteriores son válidos | 2 |
| `failed` | se detuvo antes del primer campo | 2 |
| `protected` | el mapa declaró el contenido protegido | 3 |

Tipos de fallo en el JSON: `out_of_bounds`, `bad_magic`, `invalid_argument`, `map_error`, `budget_exceeded`, `memory_exceeded`, `limit_exceeded`, `protected` y `unknown_map`.

## 7. La caja de arena

El mapa corre en un entorno construido por lista blanca. Solo existe esto:

| Disponible | |
|---|---|
| Funciones base | `assert`, `error`, `ipairs`, `select`, `tonumber`, `tostring`, `type` |
| `string` | `byte`, `char`, `len`, `lower`, `upper`, `sub`, `format` |
| `table` | `concat`, `insert`, `remove`, `unpack` |
| `math` | `abs`, `ceil`, `floor`, `max`, `min`, `tointeger`, `type`, `ult`, `huge`, `maxinteger`, `mininteger` |
| LENTE | `lente.map`, `lente.version` y el decodificador |

No existen `io`, `os`, `package`, `debug`, `coroutine`, `require`, `dofile`, `load`, `print`, `pairs`, `next`, `pcall`, `getmetatable`, `setmetatable`, `collectgarbage`, `string.rep`, los patrones (`find`, `match`, `gsub`, `gmatch`) ni `math.random`. Motivos:

- **Nada que toque el equipo**: ni archivos, ni procesos, ni variables de entorno.
- **Nada que no se pueda interrumpir**: el presupuesto de instrucciones de Lua no corta el tiempo que pasa dentro de una función en C, así que se quitaron las que pueden tardar mucho con un solo llamado (`string.rep`, los patrones).
- **Resultados reproducibles**: sin azar, sin reloj y sin orden de iteración de tablas (`pairs`, `next`). `tostring` de una tabla devuelve `"table"`, sin dirección de memoria, y `string.format` rechaza `%p`.
- **Solo texto**: un mapa se carga siempre como texto; el bytecode precompilado se rechaza porque Lua no lo valida.

### Límites

Definidos en [`src/engine/limits.zon`](../src/engine/limits.zon):

| Límite | Valor |
|---|---|
| Instrucciones de Lua por ejecución | 50 000 000 |
| Memoria del estado de Lua | 64 MiB |
| Campos por análisis | 400 000 |
| Profundidad de anidamiento | 64 |
| Longitud de una cadena leída | 64 KiB |
| Tamaño del código de un mapa | 1 MiB |
| Mapas cargados a la vez | 64 |

Un programa que embebe el motor puede pasar sus propios límites (`lente_limits` en C).

## 8. Dónde busca LENTE los mapas

1. Los tres mapas del repositorio van incluidos en el binario: `elf`, `mfmt` y `larc`.
2. `--maps CARPETA` carga todos los `.lua` de una carpeta, en orden alfabético.
3. `--map NOMBRE` elige un mapa cargado; `--map archivo.lua` carga ese archivo y usa el primer mapa que define.
4. Sin `--map`, LENTE elige el mapa a partir de la firma del archivo ([`src/core/magic.zon`](../src/core/magic.zon)).

`lente maps` lista lo que hay cargado. Para que un formato tuyo se reconozca solo, añade su firma a `magic.zon` con el nombre de su mapa.

## 9. Buenas prácticas

- **Valida pronto**: un `d:check` justo después de leer una versión o un tamaño da un error claro en vez de un fallo diez campos más tarde.
- **Acota antes de multiplicar**: comprueba los factores antes de calcular un tamaño (`maps/mfmt.lua` limita el ancho y el alto) para que un archivo malicioso no pida un arreglo absurdo.
- **Prefiere arreglos de primitivos** cuando los elementos no necesitan campos propios.
- **Compara con una herramienta de referencia** cuando exista. El mapa ELF se valida contra `readelf` en siete binarios (`zig build elf-check`).
- **Detente ante lo protegido**: si el formato tiene una bandera de cifrado, usa `d:protected`. LENTE identifica, no descifra.
