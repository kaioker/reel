// reel-swap <a> <b>: exchanges two folders in one step (renamex_np with RENAME_SWAP), so an update that's cut off
// part-way — power loss, a crash — never leaves Reel missing: the app is always either the old version or the
// new one. Used by the updater's helper (Updater.swift); only the C library, so it runs from anywhere.
#include <stdio.h>
#include <string.h>
#include <errno.h>

int main(int argc, char **argv) {
    if (argc != 3) { fprintf(stderr, "usage: reel-swap <a> <b>\n"); return 2; }
    if (renamex_np(argv[1], argv[2], RENAME_SWAP) != 0) {
        fprintf(stderr, "reel-swap: %s\n", strerror(errno));
        return 1;
    }
    return 0;
}
