/*
 * The smallest program that embeds the LENTE map engine.
 *
 * It loads a map, parses a file with it and prints the result as JSON. It
 * links against the engine only: none of the rest of LENTE is involved, and
 * the engine itself never opens a file. Reading them is this program's job.
 *
 *   minimal <map.lua> <map-name> <data-file>
 */
#include <stdio.h>
#include <stdlib.h>

#include "lente.h"

static unsigned char *read_file(const char *path, size_t *length) {
    FILE *file = fopen(path, "rb");
    if (file == NULL) return NULL;
    unsigned char *data = NULL;
    size_t used = 0, capacity = 0;
    for (;;) {
        if (used == capacity) {
            capacity = capacity == 0 ? 4096 : capacity * 2;
            unsigned char *grown = realloc(data, capacity);
            if (grown == NULL) {
                free(data);
                fclose(file);
                return NULL;
            }
            data = grown;
        }
        size_t got = fread(data + used, 1, capacity - used, file);
        if (got == 0) break;
        used += got;
    }
    fclose(file);
    *length = used;
    return data;
}

int main(int argc, char **argv) {
    if (argc != 4) {
        fprintf(stderr, "usage: %s <map.lua> <map-name> <data-file>\n", argv[0]);
        return 1;
    }

    size_t source_length = 0, data_length = 0;
    unsigned char *source = read_file(argv[1], &source_length);
    unsigned char *data = read_file(argv[3], &data_length);
    if (source == NULL || data == NULL) {
        fprintf(stderr, "cannot read the map or the data file\n");
        return 1;
    }

    lente_engine *engine = lente_engine_new(NULL);
    if (engine == NULL) {
        fprintf(stderr, "cannot create the engine\n");
        return 1;
    }
    if (lente_engine_load_map(engine, argv[1], (const char *)source, source_length) < 0) {
        fprintf(stderr, "the map did not load: %s\n", lente_engine_error(engine));
        return 1;
    }

    char *json = NULL;
    lente_status status = lente_engine_parse_json(engine, argv[2], data, data_length, &json, NULL);
    if (status == LENTE_ERROR) {
        fprintf(stderr, "the engine could not run\n");
        return 1;
    }
    fputs(json, stdout);

    lente_string_free(json);
    lente_engine_free(engine);
    free(source);
    free(data);
    /* The same exit codes the lente tool uses: 0 ok, 2 partial or failed, 3 protected. */
    return status == LENTE_OK ? 0 : (status == LENTE_PROTECTED ? 3 : 2);
}
