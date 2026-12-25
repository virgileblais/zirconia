#pragma once
#include <stddef.h>

typedef struct ZVault ZVault;
typedef struct {
    float *vertices; /* 3 position + 3 normal floats per vertex */
    size_t count;
} ZMesh;

// All strings use UTF-8. Free each result and each non-null error with z_free.
// The caller must retain the handle until all worker calls have returned.
ZVault *z_open(const char *root, const char *db, char **error);
char *z_call(const ZVault *vault, const char *command, const char *input, const char *options, char **error);
void z_cancel(const ZVault *vault);
void z_close(ZVault *vault);
void z_free(char *result);
ZMesh z_model(const char *path, char **error);
void z_model_free(ZMesh mesh);
