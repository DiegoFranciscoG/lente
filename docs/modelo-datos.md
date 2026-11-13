# Modelo de datos — LENTE

Un **proyecto LENTE** es una carpeta con tres cosas: los mapas `.lua`, un archivo de configuración y una base SQLite (`lente.db`) con lo que el analista va aprendiendo. Este documento describe esa base.

Los identificadores F-xx, R-xx y S-xx remiten a [`investigacion.md`](investigacion.md).

## 1. Qué se guarda y qué no

| Se guarda | No se guarda |
|-----------|--------------|
| Ruta, SHA-256 y tamaño de cada archivo analizado | El archivo analizado: nunca se copia al proyecto ni al repositorio (R-10) |
| Anotaciones y hallazgos por desplazamiento | El árbol de campos parseado: se recalcula; es reproducible a partir del archivo, el mapa y la versión del motor |
| Qué mapa se aplicó, con su hash, y cómo terminó | Datos personales: el autor de una anotación es un alias opcional |

## 2. Diagrama entidad-relación

```mermaid
erDiagram
    ORIGIN_KIND ||--o{ TARGET : "classifies"
    PROTECTION_STATE ||--o{ TARGET : "classifies"
    TARGET ||--o{ ANNOTATION : "has"
    TARGET ||--o{ FINDING : "has"
    TARGET ||--o{ MAP_RUN : "parsed by"
    FINDING_KIND ||--o{ FINDING : "classifies"
    FINDING_SEVERITY ||--o{ FINDING : "ranks"
    RUN_STATUS ||--o{ MAP_RUN : "classifies"

    TARGET {
        INTEGER id PK
        TEXT path
        TEXT sha256 UK
        INTEGER size_bytes
        TEXT detected_type
        TEXT origin FK
        TEXT protection FK
        TEXT first_seen_at
        TEXT last_analyzed_at
    }
    ANNOTATION {
        INTEGER id PK
        INTEGER target_id FK
        INTEGER byte_offset
        INTEGER byte_length
        TEXT label
        TEXT comment
        TEXT author
        TEXT created_at
        TEXT updated_at
    }
    FINDING {
        INTEGER id PK
        INTEGER target_id FK
        TEXT kind FK
        TEXT severity FK
        INTEGER byte_offset
        INTEGER byte_length
        TEXT detail
        TEXT found_at
    }
    MAP_RUN {
        INTEGER id PK
        INTEGER target_id FK
        TEXT map_name
        TEXT map_version
        TEXT map_sha256
        TEXT engine_version
        TEXT status FK
        INTEGER error_offset
        TEXT error_message
        TEXT ran_at
    }
    ORIGIN_KIND {
        TEXT code PK
        TEXT description
    }
    PROTECTION_STATE {
        TEXT code PK
        TEXT description
        INTEGER blocks_analysis
    }
    FINDING_KIND {
        TEXT code PK
        TEXT description
    }
    FINDING_SEVERITY {
        TEXT code PK
        TEXT description
        INTEGER rank
    }
    RUN_STATUS {
        TEXT code PK
        TEXT description
    }
```

## 3. Entidades

### `target` — archivo bajo análisis

| Campo | Tipo | Restricciones | Notas |
|-------|------|---------------|-------|
| `id` | INTEGER | PK | |
| `path` | TEXT | NOT NULL, no vacío | Relativa a la carpeta del proyecto cuando el archivo está dentro de ella |
| `sha256` | TEXT | NOT NULL, UNIQUE, 64 hexadecimales en minúscula | Identidad real del archivo |
| `size_bytes` | INTEGER | NOT NULL, ≥ 0 | |
| `detected_type` | TEXT | Opcional | Resultado de la detección por número mágico |
| `origin` | TEXT | NOT NULL, FK a `origin_kind` | Origen declarado por quien analiza (R-02) |
| `protection` | TEXT | NOT NULL, por defecto `none`, FK a `protection_state` | Si bloquea el análisis, no hay parseo (R-03) |
| `first_seen_at` | TEXT | NOT NULL, UTC `YYYY-MM-DDTHH:MM:SSZ` | |
| `last_analyzed_at` | TEXT | Opcional, mismo formato | |

### `annotation` — nota del analista sobre un rango de bytes

| Campo | Tipo | Restricciones | Notas |
|-------|------|---------------|-------|
| `id` | INTEGER | PK | |
| `target_id` | INTEGER | NOT NULL, FK a `target`, borrado en cascada | |
| `byte_offset` | INTEGER | NOT NULL, ≥ 0 | |
| `byte_length` | INTEGER | NOT NULL, ≥ 1 | El rango debe caber en el archivo |
| `label` | TEXT | NOT NULL, de 1 a 64 caracteres | |
| `comment` | TEXT | NOT NULL, por defecto vacío | |
| `author` | TEXT | NOT NULL, por defecto vacío, máximo 32 caracteres | Alias libre; nunca se exige un nombre real |
| `created_at`, `updated_at` | TEXT | NOT NULL, UTC; `updated_at` ≥ `created_at` | |

### `finding` — algo que el análisis estático detectó por sí mismo

| Campo | Tipo | Restricciones | Notas |
|-------|------|---------------|-------|
| `id` | INTEGER | PK | |
| `target_id` | INTEGER | NOT NULL, FK a `target`, borrado en cascada | |
| `kind` | TEXT | NOT NULL, FK a `finding_kind` | |
| `severity` | TEXT | NOT NULL, por defecto `info`, FK a `finding_severity` | Es informativa: LENTE no califica vulnerabilidades |
| `byte_offset`, `byte_length` | INTEGER | Igual que en `annotation` | |
| `detail` | TEXT | NOT NULL | |
| `found_at` | TEXT | NOT NULL, UTC | |

### `map_run` — una ejecución de un mapa sobre un objetivo

| Campo | Tipo | Restricciones | Notas |
|-------|------|---------------|-------|
| `id` | INTEGER | PK | |
| `target_id` | INTEGER | NOT NULL, FK a `target`, borrado en cascada | |
| `map_name` | TEXT | NOT NULL, no vacío | |
| `map_version` | TEXT | NOT NULL | Versión que declara el propio mapa |
| `map_sha256` | TEXT | NOT NULL, 64 hexadecimales | Hash del archivo `.lua` que se ejecutó |
| `engine_version` | TEXT | NOT NULL | |
| `status` | TEXT | NOT NULL, FK a `run_status` | |
| `error_offset` | INTEGER | Opcional, ≥ 0 | Desplazamiento donde falló, si el error es posicional |
| `error_message` | TEXT | Obligatorio si `status` no es `ok`; prohibido si lo es | |
| `ran_at` | TEXT | NOT NULL, UTC | |

## 4. Catálogos

Son tablas, no listas escritas en el código: añadir un valor es insertar una fila en una migración.

| Catálogo | Valores iniciales | De dónde salen |
|----------|-------------------|----------------|
| `origin_kind` | `own`, `free_software`, `public_format`, `authorized` | Los cuatro objetivos legítimos del proyecto; se apoyan en el art. 134 del Código de Ingenios (F-32) |
| `protection_state` | `none`, `encrypted`, `protected`; la columna `blocks_analysis` decide si se detiene el análisis | Regla R-03 y arts. 127–130 (F-32) |
| `finding_kind` | `string`, `url`, `embedded_format`, `high_entropy` | Funciones del núcleo de análisis |
| `finding_severity` | `info`, `review` | "Severidad informativa" del documento de partida |
| `run_status` | `ok`, `partial`, `error` | Resultados posibles del motor de mapas |

Los catálogos que dependen de un estándar externo (por ejemplo los valores de `e_machine` del gABI, F-12) no viven en la base: van dentro de los mapas `.lua`, que es donde se usan.

## 5. Reglas de negocio

| Regla | Dónde se hace cumplir | Fuente |
|-------|-----------------------|--------|
| Todo objetivo declara su origen | `origin NOT NULL` y clave foránea | R-02 |
| Un objetivo cifrado o protegido no se parsea | Disparador `map_run_respects_protection`, que lee `blocks_analysis` | R-03 |
| Un archivo que cambia es otro objetivo | `sha256 UNIQUE` y disparador `target_identity_is_immutable` | R-10 |
| Anotaciones y hallazgos caben dentro del archivo | Disparadores `*_inside_target_*` | R-06 |
| Una ejecución fallida explica por qué; una correcta no lleva error | `CHECK` en `map_run` | R-06 |
| El resultado es reproducible | `map_sha256` y `engine_version` en cada ejecución | Prueba T-11 |
| Tipos estrictos y claves foráneas activas | Tablas `STRICT`; `PRAGMA foreign_keys = ON` en cada conexión | R-07 |
| Fechas válidas y en un solo formato | `CHECK` que compara cada fecha con su propia salida por `strftime` | R-07 |
| Mínimo de datos personales | `author` es un alias opcional; `path` se guarda relativa cuando es posible y la exportación a JSON la omite salvo que se pida | S-02 |

## 6. Migraciones y datos de ejemplo

- [`migrations/V1__initial_schema.sql`](../migrations/V1__initial_schema.sql): esquema completo de la versión 1. Termina con `PRAGMA user_version = 1`.
- [`seeds/demo.sql`](../seeds/demo.sql): datos ficticios (tres objetivos sintéticos, hashes inventados, alias `analyst-01`).

**Cómo se versiona.** No hay Flyway ni Alembic para Zig, así que el esquema usa lo que SQLite ya trae: el entero `user_version` de la cabecera de la base. El ejecutor de migraciones (fase F7) aplica en orden y dentro de una transacción los archivos `V<n>__*.sql` cuyo número sea mayor que `user_version`. La convención de nombres es la de Flyway.

**Validación hecha en esta fase.** La migración y los datos de ejemplo se aplicaron a una base en memoria con SQLite 3.50.4. `foreign_key_check` e `integrity_check` salen limpios y 21 operaciones inválidas se rechazan como se espera: origen desconocido o ausente, hash mal formado o duplicado, fecha imposible, texto en una columna entera, cambio de hash o de tamaño de un objetivo, rangos fuera del archivo, ejecución de un mapa sobre un objetivo cifrado y ejecuciones con estado incoherente. Esas comprobaciones se convertirán en pruebas automáticas cuando exista el ejecutor de migraciones.
