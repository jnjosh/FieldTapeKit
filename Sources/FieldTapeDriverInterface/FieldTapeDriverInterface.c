#include "FieldTapeDriverInterface.h"
#include "FieldTapeDriverClient.h"

#include <IOKit/IOKitLib.h>
#include <dispatch/dispatch.h>
#include <mach/mach.h>
#include <stdlib.h>

int32_t FieldTapeDriverOpen(FieldTapeDriverConnection * connection)
{
    *connection = 0;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching(FIELD_TAPE_DRIVER_SERVICE_NAME));
    if (service == IO_OBJECT_NULL) return kIOReturnNotFound;
    io_connect_t opened = IO_OBJECT_NULL;
    kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, &opened);
    IOObjectRelease(service);
    if (result == KERN_SUCCESS) *connection = opened;
    return result;
}

int32_t FieldTapeDriverCall(FieldTapeDriverConnection connection, uint32_t selector, const void * input,
                            size_t inputLength, void * output, size_t * outputLength)
{
    return IOConnectCallStructMethod(connection, selector, input, inputLength, output, outputLength);
}

void FieldTapeDriverClose(FieldTapeDriverConnection connection)
{
    if (connection != IO_OBJECT_NULL) IOServiceClose(connection);
}

struct FieldTapeDriverWatch {
    IONotificationPortRef port;
    io_iterator_t matched;
    io_iterator_t terminated;
    dispatch_queue_t queue;
    FieldTapeDriverWatchHandler handler;
    void * context;
};

// Reports each service in the iterator, which also arms its notification again.
static void drain(struct FieldTapeDriverWatch * watch, io_iterator_t iterator, uint32_t appeared)
{
    io_service_t service;
    while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        uint64_t registryID = 0;
        if (IORegistryEntryGetRegistryEntryID(service, &registryID) == KERN_SUCCESS) {
            watch->handler(watch->context, appeared, registryID);
        }
        IOObjectRelease(service);
    }
}

static void matched(void * refcon, io_iterator_t iterator) { drain(refcon, iterator, 1); }
static void terminated(void * refcon, io_iterator_t iterator) { drain(refcon, iterator, 0); }

static void drainBoth(void * refcon)
{
    struct FieldTapeDriverWatch * watch = refcon;
    drain(watch, watch->matched, 1);
    drain(watch, watch->terminated, 0);
}

static void teardown(void * refcon)
{
    struct FieldTapeDriverWatch * watch = refcon;
    if (watch->matched != IO_OBJECT_NULL) IOObjectRelease(watch->matched);
    if (watch->terminated != IO_OBJECT_NULL) IOObjectRelease(watch->terminated);
    if (watch->port != NULL) IONotificationPortDestroy(watch->port);
    watch->matched = watch->terminated = IO_OBJECT_NULL;
    watch->port = NULL;
}

FieldTapeDriverWatchRef FieldTapeDriverWatchStart(FieldTapeDriverWatchHandler handler, void * context, int32_t * error)
{
    *error = 0;
    struct FieldTapeDriverWatch * watch = calloc(1, sizeof(struct FieldTapeDriverWatch));
    if (watch == NULL) { *error = kIOReturnNoMemory; return NULL; }
    watch->handler = handler;
    watch->context = context;
    watch->queue = dispatch_queue_create("com.jnjosh.FieldTapeKit.driver-watch", DISPATCH_QUEUE_SERIAL);
    watch->port = IONotificationPortCreate(kIOMainPortDefault);
    if (watch->port == NULL) { *error = kIOReturnNoMemory; goto fail; }
    IONotificationPortSetDispatchQueue(watch->port, watch->queue);
    // Each call takes one reference to its matching dictionary.
    kern_return_t result = IOServiceAddMatchingNotification(watch->port, kIOFirstMatchNotification,
                                                            IOServiceNameMatching(FIELD_TAPE_DRIVER_SERVICE_NAME),
                                                            matched, watch, &watch->matched);
    if (result == KERN_SUCCESS) {
        result = IOServiceAddMatchingNotification(watch->port, kIOTerminatedNotification,
                                                  IOServiceNameMatching(FIELD_TAPE_DRIVER_SERVICE_NAME),
                                                  terminated, watch, &watch->terminated);
    }
    if (result != KERN_SUCCESS) { *error = result; goto fail; }
    // The services already there, on the watch's queue, so every report comes from it in order.
    dispatch_async_f(watch->queue, watch, drainBoth);
    return watch;

fail:
    dispatch_sync_f(watch->queue, watch, teardown);
    dispatch_release(watch->queue);
    free(watch);
    return NULL;
}

void FieldTapeDriverWatchStop(FieldTapeDriverWatchRef watch)
{
    if (watch == NULL) return;
    dispatch_sync_f(watch->queue, watch, teardown);
    dispatch_release(watch->queue);
    free(watch);
}

int32_t FieldTapeDriverOpenService(uint64_t registryID, FieldTapeDriverConnection * connection)
{
    *connection = 0;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(registryID));
    if (service == IO_OBJECT_NULL) return kIOReturnNotFound;
    io_connect_t opened = IO_OBJECT_NULL;
    kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, &opened);
    IOObjectRelease(service);
    if (result == KERN_SUCCESS) *connection = opened;
    return result;
}
