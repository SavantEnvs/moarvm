/* Shared helpers for the MoarVM file-input (AFL) harnesses.
 * MoarVM reports malformed input with MVM_exception_throw_adhoc, which (outside a running
 * interpreter with a handler) prints "Unhandled exception" and exit(1)s.  That is the library's
 * documented reaction to bad input, so these are file-input targets (one process per input),
 * not in-process libFuzzer harnesses. */
#include <moar.h>
#include <stdio.h>
#include <stdlib.h>

static unsigned char *read_input(const char *path, size_t *len) {
    FILE *f = fopen(path, "rb");
    if (!f) { perror(path); exit(2); }
    size_t cap = 4096, n = 0;
    unsigned char *buf = malloc(cap);
    size_t r;
    while ((r = fread(buf + n, 1, cap - n, f)) > 0) {
        n += r;
        if (n == cap) { cap *= 2; buf = realloc(buf, cap); }
    }
    fclose(f);
    *len = n;
    return buf;
}

#define ROOT(s)  MVM_gc_root_temp_push(tc, (MVMCollectable **)&(s))
