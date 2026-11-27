// Read-only: reads one file from an OP-1 in MTP mode over and over with libmtp, in one session, to see whether libmtp's
// way of reading ever stalls (docs/plans/read-stall-investigation.md). It keeps nothing, sends no writes or deletes, and
// stops at the first read that fails or gives different bytes.
// Usage: op1-libmtp-reads <path on the OP-1> [times, 100 by default] [--debug]
// --debug has libmtp print each USB read of the first file read, which shows how much it asks for at a time.
// Build: see PROBE-NOTES.md, 2026-11-25. It needs Homebrew's libmtp.
#include <CommonCrypto/CommonDigest.h>
#include <libmtp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>

#define OP1_VENDOR 0x2367
#define OP1_PRODUCT 0x0102

typedef struct { CC_SHA256_CTX hash; unsigned long long bytes; } Sink;

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

static uint16_t put(void *params, void *priv, uint32_t length, unsigned char *data, uint32_t *taken) {
    (void)params;
    Sink *sink = priv;
    CC_SHA256_Update(&sink->hash, data, length);
    sink->bytes += length;
    *taken = length;
    return LIBMTP_HANDLER_RETURN_OK;
}

/// The item named `name` (ignoring case) in `parent`, or 0.
static uint32_t find(LIBMTP_mtpdevice_t *device, uint32_t storage, uint32_t parent, const char *name, uint64_t *size) {
    LIBMTP_file_t *file = LIBMTP_Get_Files_And_Folders(device, storage, parent), *next;
    uint32_t found = 0;
    for (; file; file = next) {
        next = file->next;
        if (!found && file->filename && strcasecmp(file->filename, name) == 0) {
            found = file->item_id;
            *size = file->filesize;
        }
        LIBMTP_destroy_file_t(file);
    }
    return found;
}

int main(int argc, char **argv) {
    const char *path = NULL;
    long times = 100;
    int debug = 0;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--debug") == 0) debug = 1;
        else if (!path) path = argv[i];
        else times = strtol(argv[i], NULL, 10);
    }
    if (!path || times < 1) {
        fprintf(stderr, "usage: op1-libmtp-reads <path on the OP-1> [times] [--debug]\n");
        return 2;
    }
    setvbuf(stdout, NULL, _IOLBF, 0);
    LIBMTP_Init();

    LIBMTP_raw_device_t *devices = NULL;
    int count = 0;
    LIBMTP_error_number_t error = LIBMTP_Detect_Raw_Devices(&devices, &count);
    if (error != LIBMTP_ERROR_NONE) {
        printf("No MTP device found (libmtp error %d).\n", error);
        free(devices);
        return 1;
    }
    LIBMTP_mtpdevice_t *device = NULL;
    for (int i = 0; i < count && !device; i++) {
        printf("Found %04x:%04x\n", devices[i].device_entry.vendor_id, devices[i].device_entry.product_id);
        // Only ever the OP-1, never another MTP device that happens to be plugged in.
        if (devices[i].device_entry.vendor_id != OP1_VENDOR || devices[i].device_entry.product_id != OP1_PRODUCT) continue;
        device = LIBMTP_Open_Raw_Device_Uncached(&devices[i]);
    }
    free(devices);
    if (!device || !device->storage) {
        printf("Couldn't open an OP-1 in MTP mode. Quit FieldCheck, FieldKit and Image Capture, then enter MTP mode again.\n");
        if (device) LIBMTP_Release_Device(device);
        return 1;
    }

    char *copy = strdup(path), *rest = copy, *name;
    uint32_t handle = LIBMTP_FILES_AND_FOLDERS_ROOT;
    uint64_t size = 0;
    while (handle && (name = strsep(&rest, "/"))) {
        if (*name) handle = find(device, device->storage->id, handle, name, &size);
    }
    free(copy);
    if (!handle || handle == LIBMTP_FILES_AND_FOLDERS_ROOT) {
        printf("%s isn't on the OP-1.\n", path);
        LIBMTP_Dump_Errorstack(device);
        LIBMTP_Release_Device(device);
        return 1;
    }
    printf("Reading %s, %llu bytes, up to %ld times in one session\n", path, (unsigned long long)size, times);

    unsigned char first[CC_SHA256_DIGEST_LENGTH], digest[CC_SHA256_DIGEST_LENGTH];
    long worked = 0;
    const char *failure = NULL;
    for (long number = 1; number <= times && !failure; number++) {
        Sink sink = { .bytes = 0 };
        CC_SHA256_Init(&sink.hash);
        if (debug) LIBMTP_Set_Debug(number == 1 ? LIBMTP_DEBUG_USB : LIBMTP_DEBUG_NONE);
        double start = now();
        int result = LIBMTP_Get_File_To_Handler(device, handle, put, &sink, NULL, NULL);
        double took = now() - start;
        CC_SHA256_Final(digest, &sink.hash);
        if (result != 0) failure = "the read failed";
        else if (sink.bytes != size) failure = "the size is wrong";
        else if (number > 1 && memcmp(first, digest, sizeof digest) != 0) failure = "the bytes differ from the first read";
        char stamp[16];
        time_t wall = time(NULL);
        strftime(stamp, sizeof stamp, "%H:%M:%S", localtime(&wall));
        printf("[%s] %ld of %ld: %llu bytes in %.3f s%s%s", stamp, number, times, sink.bytes, took, failure ? ", " : "", failure ? failure : "");
        if (!failure && number == 1) {
            memcpy(first, digest, sizeof digest);
            printf(", SHA-256 ");
            for (size_t i = 0; i < sizeof digest; i++) printf("%02x", digest[i]);
        }
        printf("\n");
        if (!failure) worked++;
    }
    if (failure) LIBMTP_Dump_Errorstack(device);
    printf("%ld of %ld worked%s\n", worked, times, failure ? ", then it stopped" : "");
    // Closing the session may take the OP-1 out of MTP mode.
    LIBMTP_Release_Device(device);
    return failure ? 1 : 0;
}
