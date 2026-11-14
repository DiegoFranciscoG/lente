/*
 * LENTE map engine: describe a binary format in Lua, parse it from C.
 *
 * The engine never touches the file system or the network. The host hands it
 * the source of a map and a buffer of bytes; it hands back a JSON document
 * that describes every field and the offset it came from. Maps run in a
 * restricted Lua state bounded by an instruction budget and a memory cap, so
 * parsing an untrusted file with an untrusted map cannot take over or hang
 * the host.
 *
 * An engine is not thread-safe: use one per thread.
 *
 * Link with the lente and lua static libraries, plus libm.
 */
#ifndef LENTE_H
#define LENTE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct lente_engine lente_engine;

/* Limits of one engine. Fill it with lente_default_limits and change what
 * you need before creating the engine. */
typedef struct lente_limits {
    int32_t instruction_budget;    /* Lua instructions one run may execute */
    size_t memory_bytes;           /* memory the Lua state may hold */
    uint32_t max_nodes;            /* fields one parse may produce */
    uint16_t max_depth;            /* how deep fields may nest */
    uint32_t max_string_bytes;     /* longest string value */
    uint32_t max_map_source_bytes; /* largest map source */
} lente_limits;

typedef enum lente_status {
    LENTE_OK = 0,        /* the map described the whole buffer */
    LENTE_PARTIAL = 1,   /* it stopped early; the fields before that are valid */
    LENTE_FAILED = 2,    /* it failed before producing any field */
    LENTE_PROTECTED = 3, /* the map declared the data encrypted or protected */
    LENTE_ERROR = -1     /* bad arguments or out of memory: there is no JSON */
} lente_status;

/* Version of the engine, for example "0.1.0". */
const char *lente_version(void);

void lente_default_limits(lente_limits *limits);

/* Creates an engine. `limits` may be NULL for the defaults. Returns NULL when
 * the engine cannot be created within its memory limit. */
lente_engine *lente_engine_new(const lente_limits *limits);

void lente_engine_free(lente_engine *engine);

/* Runs the source of a map so it can register itself with lente.map.
 * `name` labels it in error messages. Returns the number of maps the source
 * defined, or -1 on failure; lente_engine_error then says why. */
int lente_engine_load_map(lente_engine *engine, const char *name,
                          const char *source, size_t source_length);

/* Why the last lente_engine_load_map failed. Empty when it did not. The text
 * belongs to the engine and is valid until the next call on it. */
const char *lente_engine_error(const lente_engine *engine);

/* Parses `data` with a loaded map. On any status other than LENTE_ERROR,
 * *json receives a NUL-terminated document (its length without the NUL in
 * *json_length, which may be NULL) to release with lente_string_free. The
 * document carries the tree, the status and, if the parse stopped, the
 * offset and the reason. */
lente_status lente_engine_parse_json(lente_engine *engine, const char *map_name,
                                     const uint8_t *data, size_t data_length,
                                     char **json, size_t *json_length);

void lente_string_free(char *text);

#ifdef __cplusplus
}
#endif

#endif /* LENTE_H */
