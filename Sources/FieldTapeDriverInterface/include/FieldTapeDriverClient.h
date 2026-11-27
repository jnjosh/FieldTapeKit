// The few IOKit calls FieldTapeKit's driver transport makes, in C, since Swift can't import IOKit on iOS. Only
// FieldTapeKit uses these. FieldTapeDriver itself includes only FieldTapeDriverInterface.h.

#ifndef FieldTapeDriverClient_h
#define FieldTapeDriverClient_h

#include <stddef.h>
#include <stdint.h>

/// An open connection to FieldTapeDriver's user client: an io_connect_t.
typedef uint32_t FieldTapeDriverConnection;

/// Called for each of FieldTapeDriver's services: `appeared` is 1 when one is published and ready, and 0 when it goes,
/// as when the OP-1 is unplugged or leaves MTP mode. `registryID` identifies the service for FieldTapeDriverOpenService.
typedef void (*FieldTapeDriverWatchHandler)(void * context, uint32_t appeared, uint64_t registryID);

typedef struct FieldTapeDriverWatch * FieldTapeDriverWatchRef;

/// Starts watching for FieldTapeDriver's services. `handler` is called on a serial queue of the watch's own, first for
/// every service already there, then for each that appears or goes. Returns NULL, with `error` set, if IOKit refuses.
FieldTapeDriverWatchRef FieldTapeDriverWatchStart(FieldTapeDriverWatchHandler handler, void * context, int32_t * error);

/// Stops the watch and frees it. After it returns, `handler` isn't called again. Don't call it from the handler.
void FieldTapeDriverWatchStop(FieldTapeDriverWatchRef watch);

/// Opens the user client of the service with this registry ID. Returns 0, or a kern_return_t: kIOReturnNotFound
/// (0xe00002f0) if the service is gone.
int32_t FieldTapeDriverOpenService(uint64_t registryID, FieldTapeDriverConnection * connection);

/// Finds FieldTapeDriver's service by name and opens its user client. Returns 0, or a kern_return_t:
/// kIOReturnNotFound (0xe00002f0) if there's no service, because the driver is off or hasn't matched an OP-1.
int32_t FieldTapeDriverOpen(FieldTapeDriverConnection * connection);

/// One IOConnectCallStructMethod. `outputLength` holds the output's capacity, and is set to what was written.
int32_t FieldTapeDriverCall(FieldTapeDriverConnection connection, uint32_t selector, const void * input,
                            size_t inputLength, void * output, size_t * outputLength);

void FieldTapeDriverClose(FieldTapeDriverConnection connection);

#endif
