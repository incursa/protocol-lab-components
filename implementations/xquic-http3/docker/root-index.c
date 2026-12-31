#define _LARGEFILE64_SOURCE
#include <stdio.h>
#include <string.h>

// demo_server joins -D and :path verbatim and opens the result in binary mode.
FILE *fopen(const char *path, const char *mode)
{
    if (strcmp(path, "/tmp/www/") == 0 && strcmp(mode, "rb") == 0) {
        path = "/tmp/www/index.html";
    }

    // On glibc x86-64, fopen64 is equivalent and avoids calling this hook again.
    return fopen64(path, mode);
}
