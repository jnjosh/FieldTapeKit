// The few IOKit calls FieldTapeKit's driver transport makes, in C, since Swift can't import IOKit on iOS. Only
// FieldTapeKit uses these. FieldTapeDriver itself includes only FieldTapeDriverInterface.h.

#ifndef FieldTapeDriverClient_h
#define FieldTapeDriverClient_h

#include <stddef.h>
#include <stdint.h>

/// An open connection to FieldTapeDriver's user client: an io_connect_t.
typedef uint32_t FieldTapeDriverConnection;

/// Finds FieldTapeDriver's service by name and opens its user client. Returns 0, or a kern_return_t:
/// kIOReturnNotFound (0xe00002f0) if there's no service, because the driver is off or hasn't matched an OP-1.
int32_t FieldTapeDriverOpen(FieldTapeDriverConnection * connection);

/// One IOConnectCallStructMethod. `outputLength` holds the output's capacity, and is set to what was written.
int32_t FieldTapeDriverCall(FieldTapeDriverConnection connection, uint32_t selector, const void * input,
                            size_t inputLength, void * output, size_t * outputLength);

void FieldTapeDriverClose(FieldTapeDriverConnection connection);

#endif
