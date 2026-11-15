# Resumen legal para revisión

> Este documento resume el diseño de LENTE desde el punto de vista legal para que lo revise un abogado antes de publicar el proyecto. **No es asesoría legal.** Las citas del Código de Ingenios se leyeron en una copia digitalizada del texto de 2016 (ver la sección 6).

## 1. Qué hace y qué no hace LENTE

LENTE es una herramienta **defensiva de análisis estático**: lee archivos y describe su estructura.

| Hace | No hace |
|---|---|
| Lee un archivo de solo lectura y muestra sus bytes, su entropía y sus cadenas | Ejecutar el archivo que analiza |
| Describe un formato con un mapa escrito en Lua | Depurar procesos ni inyectar en memoria |
| Muestra el código de un binario como instrucciones, de solo lectura | Modificar, parchear o recompilar binarios |
| Guarda anotaciones locales del analista | Generar exploits, *shellcode* ni malware |
| Identifica un archivo cifrado o protegido | Descifrar, desempaquetar ni eludir protecciones o DRM |
| | Usar la red, escanear sistemas o interceptar tráfico |

Varias de estas garantías están en el código y tienen pruebas automáticas:

- **El original no cambia** (T-01): el archivo se abre en modo lectura y se mapea sin permiso de escritura.
- **Los mapas no pueden tocar el equipo** (T-02): corren en una caja de arena sin acceso a archivos, procesos ni red.
- **El desensamblado no escribe** (T-08): el código solo circula como bytes constantes.
- **Lo protegido se detiene** (T-09): ante una firma de contenedor cifrado o una declaración del analista, el análisis termina, y la base de datos rechaza registrar análisis sobre objetivos protegidos.

## 2. Objetivos legítimos

LENTE pide declarar de dónde viene cada archivo que se registra en un proyecto, con un catálogo cerrado:

| Origen | Significado |
|---|---|
| `own` | Creado por quien analiza o de su propiedad |
| `free_software` | Software distribuido con licencia libre o de código abierto |
| `public_format` | Archivo en un formato documentado públicamente |
| `authorized` | Material analizado con permiso explícito de su titular |

`lente disasm` exige uno de los orígenes que permiten estudiar código (`own`, `free_software` o `authorized`) antes de mostrar una sola instrucción.

El material del propio repositorio es todo propio: los binarios de prueba se compilan desde [`samples/checksum.c`](../samples/checksum.c), los formatos MFMT y LARC se inventaron para el proyecto y los archivos del laboratorio los genera [`lab/files/make.sh`](../lab/files/make.sh). El repositorio no contiene binarios de terceros.

## 3. Base legal en Ecuador

**Código Orgánico de la Economía Social de los Conocimientos, Creatividad e Innovación** (Registro Oficial Suplemento 899, 9 de diciembre de 2016):

- **Art. 131**: el software se protege como obra literaria, en código fuente y en código objeto.
- **Art. 134**: enumera actividades permitidas sin autorización del titular sobre software de lícita circulación. Las relevantes para LENTE:
  - **numeral 3**: la ingeniería inversa sobre una copia legítimamente obtenida, con el único propósito de lograr la compatibilidad operativa entre programas o con fines de investigación y educativos;
  - **numeral 4**: las actividades sobre una copia legítimamente obtenida con el único propósito de probar, investigar o corregir su funcionamiento o su seguridad.
- **Arts. 127 a 130**: medidas tecnológicas de protección. El art. 130 permite eludirlas a quien necesite ejercer una limitación o excepción. **LENTE no usa esa posibilidad**: se detiene ante cualquier archivo cifrado o protegido. Es una decisión de diseño más estricta que la ley.
- **Art. 142**: define el software de código abierto, que LENTE es (licencia MIT).

## 4. Datos personales

LENTE no recoge ni transmite datos personales:

- No hay telemetría, cuentas ni conexión a internet.
- Un objetivo se identifica por su SHA-256; si se registra con una ruta absoluta, solo se guarda el nombre del archivo, para no almacenar la estructura de carpetas del equipo.
- El autor de una anotación es un alias opcional (`LENTE_AUTHOR`); nunca se pide un nombre real.
- Los datos de ejemplo son ficticios.

La Ley Orgánica de Protección de Datos Personales no se consultó directamente para esta versión (supuesto S-02 de [investigacion.md](investigacion.md)).

## 5. Licencias

El código propio es MIT ([`LICENSE`](../LICENSE)). El binario incluye código de terceros con licencias permisivas (MIT, BSD-3, NCSA, Unicode v3) y SQLite, que es de dominio público. Sus avisos se distribuyen con cada binario en [`THIRD-PARTY-NOTICES.md`](../THIRD-PARTY-NOTICES.md).

## 6. Pendiente de confirmar

| # | Asunto | Estado |
|---|---|---|
| 1 | Si los arts. 127 a 134 siguen vigentes sin cambios. El texto se leyó en la copia de 2016 de WIPO Lex; hay reformas posteriores que no se revisaron. | Supuesto S-01 |
| 2 | Si la descripción de "análisis estático de material propio, libre o con permiso" encaja en el art. 134, numerales 3 y 4, para un uso educativo y de portafolio. | Para el abogado |
| 3 | Si publicar mapas de formatos de terceros documentados públicamente requiere alguna precaución adicional. | Para el abogado |
| 4 | Si hace falta un aviso de uso aceptable en el README además de esta política. | Para el abogado |
| 5 | Aplicación de la LOPDP a una herramienta local que no trata datos personales. | Supuesto S-02 |
