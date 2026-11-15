# Metodología

Dos partes: cómo se analiza un archivo con LENTE y cómo se comprueba que LENTE hace lo que promete.

## 1. Cómo se analiza un archivo

El orden va de lo que no necesita saber nada del formato a lo que sí.

| Paso | Pregunta | Orden | Qué mirar |
|---|---|---|---|
| 1. Identificar | ¿Qué es? ¿Está protegido? | `lente info` | Tipo por número mágico, SHA-256 (identidad del archivo) y estado de protección. Si está cifrado, el análisis termina aquí. |
| 2. Medir | ¿Dónde hay estructura y dónde ruido? | `lente entropy`, `lente strings`, `lente scan` | Las zonas de entropía cercana a 8 bits por byte suelen estar comprimidas o cifradas; las cadenas y las direcciones dan pistas de campos y de formatos incrustados. |
| 3. Describir | ¿Qué significa cada byte? | `lente map` | Un mapa existente o uno nuevo; `--format paths` para revisarlo línea a línea. |
| 4. Validar | ¿El mapa dice la verdad? | herramienta de referencia | Para ELF, `readelf`; para un formato propio, un archivo construido a mano con valores conocidos. |
| 5. Anotar | ¿Qué aprendí? | `lente add`, `lente note`, `lente open` | Cada anotación queda ligada al hash del archivo y a un rango de bytes. |
| 6. Leer código | ¿Qué hace esta función? | `lente disasm --origin …` | Solo con binarios propios, libres o con permiso, y siempre de solo lectura. |

El taller (`lente open`) reúne los pasos 1 a 6 en una pantalla: el árbol del mapa junto a los bytes, la entropía de todo el archivo y las anotaciones del proyecto.

### Escribir un mapa nuevo

1. Empezar por la firma y la cabecera con `d:magic` y los primeros enteros, y comprobar los desplazamientos con `--format paths`.
2. Validar cada campo que controla un tamaño (`d:check`) antes de usarlo, con límites razonables.
3. Construir archivos de prueba a mano con valores conocidos, incluidos casos truncados y corruptos. Un mapa bueno falla con un mensaje que apunta al byte culpable.
4. Si existe una herramienta de referencia, comparar automáticamente, como hace [`tests/elf/compare-readelf.sh`](../tests/elf/compare-readelf.sh).

Referencia de la API: [mapas.md](mapas.md).

## 2. Cómo se verifica LENTE

### Pirámide de pruebas

| Nivel | Qué cubre | Dónde | Cantidad |
|---|---|---|---|
| Unitarias | Cada módulo por separado | `test` en cada archivo de `src/` | 139 |
| Integración | Las pruebas numeradas del proyecto sobre binarios reales | [`tests/`](../tests) | 19 |
| Extremo a extremo | El binario `lente` como lo usa una persona: códigos de salida, mensajes, proyecto, taller en una pseudo-terminal y el laboratorio resuelto con la propia herramienta | [`tests/cli/check.sh`](../tests/cli/check.sh) | 234 comprobaciones |
| Contra referencia | El mapa ELF frente a `readelf`; el desensamblado frente a `objdump` | `elf-check`, `cli-check` | 775 valores en 7 binarios |
| Biblioteca | El motor embebido en C y en Zig, sin el resto | `lib-check` | 2 programas |
| Fuzzing | Los analizadores con entradas arbitrarias | `zig build test --fuzz` | 4 pruebas de fuzzing |
| Rendimiento | T-12 | `zig build perf` | 2 archivos de 50 MB |
| Cobertura | Líneas ejecutadas por todo lo anterior | `zig build coverage` | umbrales 80 % y 70 % |

### Los binarios de prueba

Siete binarios se compilan en cada ejecución desde un único archivo propio, [`samples/checksum.c`](../samples/checksum.c), para cubrir las variantes de ELF sin usar software de terceros:

| Binario | Clase | Orden de bytes | Particularidad |
|---|---|---|---|
| `sample-x86_64` | 64 bits | little | estático |
| `sample-aarch64` | 64 bits | little | estático |
| `sample-arm` | 32 bits | little | estático |
| `sample-s390x` | 64 bits | **big** | arquitectura sin desensamblador en LENTE |
| `sample-mips` | 32 bits | **big** | |
| `sample-dynamic` | 64 bits | little | enlazado dinámicamente: intérprete y bibliotecas necesarias |
| `sample-object` | 64 bits | little | objeto reubicable, sin segmentos |

### Comparación con `readelf` (T-05)

El script reduce lo que dice el mapa y lo que dice `readelf` a las mismas líneas (cabecera, segmentos, secciones, símbolos y bibliotecas) y las compara con `diff`. Solo se iguala lo que una de las dos partes no puede expresar igual: los nombres de tipos propios de cada procesador, que el mapa no etiqueta, y los nombres de los símbolos de sección, que `readelf` toma de la sección porque el archivo no los guarda.

### Fuzzing (T-03)

Se usa el fuzzer integrado de Zig. Las cuatro pruebas de fuzzing reciben bytes arbitrarios: cadenas, búsqueda en ELF, un mapa con saltos e inclusiones recursivas y el mapa ELF sobre un objeto con bytes dañados. Cada una comprueba que el resultado se queda dentro de los datos y que no hay fugas. El fuzzer necesita el backend LLVM, por eso corre con `-Doptimize=ReleaseSafe`.

### Cobertura

[`tests/coverage/run.sh`](../tests/coverage/run.sh) ejecuta con kcov todas las pruebas y las 234 comprobaciones de extremo a extremo, y falla si el motor de mapas baja del 80 % o `src/` en conjunto del 70 %.

- kcov no entiende la información de depuración del backend propio de Zig: las copias que mide se compilan con LLVM.
- kcov sigue los procesos con `ptrace`; dentro de Docker necesita un contenedor desechable con `--security-opt seccomp=unconfined`.
- No cuentan los archivos de pruebas, `src/tui/terminal.zig` (necesita una terminal real; se ejercita en la prueba con pseudo-terminal) ni `src/capi.zig` (la capa C, que verifica `lib-check`).
- El código Lua del preludio (`src/engine/prelude.lua`) no lo mide kcov; lo cubren las pruebas del motor.

### Rendimiento (T-12)

El archivo se genera en memoria para no medir el disco y se lee tres veces; cuenta la mediana. Dos formas opuestas:

- **Contenedor LARC** de 50,3 MB con 20 000 entradas, la mitad imágenes leídas a través de una inclusión: 200 005 campos. Mide el coste de cada campo al pasar de Lua al motor.
- **Imagen MFMT** de 50 MB: un único arreglo de 50 millones de bytes, que debe quedar como un solo campo.

Última medición, en Docker Desktop con 8 núcleos: 208 ms para el contenedor y 0,1 ms para la imagen. El límite es 2 000 ms.

### Reproducibilidad (T-11)

El JSON de un análisis no depende del equipo: claves en orden fijo, sin hora ni rutas, y el estado de Lua se crea con semilla fija. La prueba compara byte a byte la salida de dos motores distintos y de dos procesos distintos.
