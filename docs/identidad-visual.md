# Identidad visual — LENTE

Propuesta para revisión. El logo, la paleta y la interfaz de terminal cuentan lo mismo que hace el programa: **bytes crudos que, bajo la lente, se convierten en campos con nombre**.

![Banner de LENTE](../assets/brand/banner.svg)

## 1. Concepto

| Elemento | Qué se ve | Qué significa |
|----------|-----------|---------------|
| **Icono** | Una rejilla gris de bytes y una lente encima. Bajo el cristal, dos bytes se funden en una pieza ámbar y otros dos quedan separados, en cian y en claro. | Es exactamente lo que hace el motor de mapas: agrupa bytes en campos (un `u16` y dos `u8`). Fuera de la lente todo sigue siendo ruido. |
| **Nombre** | Letras trazadas con líneas rectas; la diagonal de la N va en ámbar. | La diagonal repite el mango de la lente. Al estar dibujadas, no dependen de ninguna fuente instalada. |
| **Firma** | `00000000  4C 45 4E 54 45  \|LENTE\|` | El nombre visto con su propia herramienta: desplazamiento, bytes en hexadecimal y columna ASCII. `4C 45 4E 54 45` son los bytes de la palabra LENTE. |
| **Textura** | Cuatro líneas de volcado hexadecimal al fondo. | Los primeros 32 bytes de una cabecera ELF64, con la firma `7F 45 4C 46` y el campo `e_machine` (`3E 00`, x86-64) resaltados: el formato de referencia del proyecto. |

## 2. Archivos

| Archivo | Uso |
|---------|-----|
| [`assets/brand/icon.svg`](../assets/brand/icon.svg) | Icono cuadrado: avatar del repositorio, documentación |
| [`assets/brand/banner.svg`](../assets/brand/banner.svg) | Cabecera del README. Lleva su propio fondo oscuro, así que se ve igual en el tema claro y en el oscuro de GitHub |

En el terminal, donde no hay imágenes, la marca es texto: `◎ LENTE` en la barra de título (`(o) LENTE` si el terminal no admite Unicode).

## 3. Paleta

Dos temas con los mismos papeles. El oscuro es el principal porque es donde vive una herramienta de terminal.

| Papel | Tema oscuro | Contraste sobre fondo / panel | Tema claro | Contraste sobre fondo / panel |
|-------|-------------|-------------------------------|------------|-------------------------------|
| Fondo | `#0B0F14` | — | `#FBFAF7` | — |
| Panel | `#121923` | — | `#F1EFEA` | — |
| Borde | `#2A3644` | decorativo | `#D5D0C6` | decorativo |
| Texto | `#E6EDF3` | 16,27 / 14,95 | `#1B2430` | 15,00 / 13,62 |
| Texto secundario | `#8B98A8` | 6,55 / 6,02 | `#4F5B6A` | 6,62 / 6,02 |
| Atenuado | `#7D8A9A` | 5,47 / 5,02 | `#5F6B79` | 5,20 / 4,73 |
| **Ámbar** (foco) | `#F5A524` | 9,42 / 8,65 | `#8F5400` | 5,86 / 5,32 |
| **Cian** (posición) | `#56C2E6` | 9,39 / 8,62 | `#0B6E8F` | 5,53 / 5,02 |
| Verde | `#7BD88F` | 11,04 / 10,14 | `#1E7B3A` | 5,09 / 4,63 |
| Violeta | `#B48EF7` | 7,46 / 6,86 | `#6B3FC4` | 6,42 / 5,83 |
| Rojo | `#F47067` | 6,74 / 6,19 | `#B42318` | 6,30 / 5,72 |

Todos los colores de texto superan 4,5:1 en ambos fondos (criterio 1.4.3 de WCAG 2.2). Los contrastes se calcularon con la fórmula de luminancia relativa de WCAG, sin redondear al comparar.

## 4. Qué significa cada color en el taller

El color nunca es decorativo: cada uno responde a una pregunta.

| Color | Dónde aparece | Pregunta que responde |
|-------|---------------|-----------------------|
| Ámbar | Campo seleccionado, en el árbol y en el hex a la vez | ¿Qué estoy mirando ahora? |
| Cian | Desplazamientos y direcciones | ¿Dónde está? |
| Verde | Bytes ASCII imprimibles y su columna de texto; resultados correctos | ¿Esto es texto? |
| Atenuado | Bytes `00` | ¿Esto es relleno? |
| Violeta | Bytes de `80` a `FF` | ¿Esto es binario denso? |
| Rojo | Errores del mapa; tramo alto de la barra de entropía | ¿Qué falló o qué parece cifrado? |
| Texto | Todo lo demás | — |

La barra de entropía usa una sola rampa de frío a cálido: atenuado, cian, ámbar y rojo, de 0 a 8 bits por byte.

## 5. Reglas de accesibilidad

1. **Nunca solo color** (WCAG 1.4.1). El campo seleccionado se marca además con corchetes en el hex (`[3E 00]`) y con `»` en el árbol. Las clases de byte se deducen también de la columna ASCII. Los errores llevan la palabra `error` y el desplazamiento.
2. **`NO_COLOR`**: si la variable existe y no está vacía, no se emite ningún color; la interfaz sigue siendo utilizable por la regla anterior.
3. **Degradación**: color verdadero si el terminal lo admite; si no, la paleta de 16 colores ANSI (ámbar → amarillo, cian → cian, verde → verde, violeta → magenta, rojo → rojo, atenuado → negro brillante).
4. **Tema claro** disponible desde el primer día, con los mismos papeles.
5. **Sin tipografía propia**: el terminal usa la fuente de quien lo abre. En la documentación, bloques monoespaciados.

## 6. Maqueta del taller

Boceto de la pantalla principal con la identidad aplicada. El campo `machine` está seleccionado: aparecería en ámbar, con `»` en el árbol y entre corchetes en el hex.

```text
┌ ◎ LENTE ─ samples/checksum-x86_64 · ELF64 x86-64 · 664 664 bytes ────── mapa: elf 0.1.0 · ok ┐
│ ESTRUCTURA                         │ HEX                                                     │
│ ▾ elf_header               0x0000  │ 00000000  7F 45 4C 46 02 01 01 00  |.ELF....|           │
│   ▸ ident                  0x0000  │ 00000008  00 00 00 00 00 00 00 00  |........|           │
│     type        EXEC       0x0010  │ 00000010  02 00[3E 00]01 00 00 00  |..>.....|           │
│   » machine     X86_64     0x0012  │ 00000018  10 15 00 01 00 00 00 00  |........|           │
│     version     1          0x0014  │ 00000020  40 00 00 00 00 00 00 00  |@.......|           │
│     entry       0x1001510  0x0018  │ 00000028  98 22 0A 00 00 00 00 00  |."......|           │
│ ▸ program_headers [6]      0x0040  │ 00000030  00 00 00 00 40 00 38 00  |....@.8.|           │
│ ▸ section_headers [12]     0xA2298 │ 00000038  06 00 40 00 0C 00 0B 00  |..@.....|           │
│ ▸ symbols [181]            0x9F0A0 │                                                         │
├────────────────────────────────────┴─────────────────────────────────────────────────────────┤
│ campo   elf_header.machine = 62 (X86_64) · u16le · 0x0012–0x0013                             │
│ entropía ▁▁▁▂▂▃▅▇▇▇▆▅▃▂▂▁▁▁▁▂▃▃▂▁   0,0 ─ 8,0 bits/byte   media 5,31                         │
│ q salir · / buscar · g ir a · m mapas · a anotar · d desensamblar · ? ayuda                  │
└──────────────────────────────────────────────────────────────────────────────────────────────┘
```

Los valores de la maqueta son ilustrativos.

## 7. Dónde viven estos valores

Ningún color ni texto de interfaz está escrito en el código:

- **Temas**: [`src/tui/theme.dark.zon`](../src/tui/theme.dark.zon) y [`src/tui/theme.light.zon`](../src/tui/theme.light.zon), con los papeles de la sección 3 y, para cada uno, el color de la paleta de 16 colores ANSI que lo sustituye. Se eligen con `LENTE_THEME`. La propuesta inicial era escribirlos en Lua; se usó ZON, el formato de datos de Zig, porque se comprueba al compilar y no necesita ejecutar nada.
- **Contraste**: una prueba de [`src/tui/theme.zig`](../src/tui/theme.zig) recalcula con la fórmula de WCAG el contraste de cada color de texto de cada tema sobre las dos superficies y falla si alguno baja de 4,5:1.
- **Textos**: [`src/cli/messages.es.zon`](../src/cli/messages.es.zon) y [`src/cli/messages.en.zon`](../src/cli/messages.en.zon), elegidos con `LENTE_LANG` o, si falta, con `LANG`. Una prueba exige que ambos idiomas tengan los mismos mensajes con los mismos huecos.
- **Señales que no dependen del color**: el campo seleccionado lleva `»` en el árbol y corchetes en el hex; el panel activo, corchetes en su título; los retos resueltos del laboratorio, `[x]`.
- **Modos de color**: color verdadero cuando la terminal lo admite, la paleta de 16 colores si no, y ninguno con `NO_COLOR`. Sin UTF-8 en el entorno, el taller dibuja solo con ASCII (`(o) LENTE`, `|`, `-`).

## 8. Capturas

Las capturas del README las dibuja el propio taller: `lente open <archivo> --render 122x30 --keys … --svg` guarda el fotograma como SVG con los colores del tema. Son exactamente lo que muestra la terminal, sin maquetas.

## 9. Pendiente

- Imagen social del repositorio en PNG (1280 × 640): GitHub no acepta SVG para ella.
- Variante simplificada del icono para 16 px (a ese tamaño la rejilla no se distingue).
