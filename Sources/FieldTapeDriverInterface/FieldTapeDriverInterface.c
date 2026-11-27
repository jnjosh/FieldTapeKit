#include "FieldTapeDriverInterface.h"
#include "FieldTapeDriverClient.h"

#include <IOKit/IOKitLib.h>
#include <mach/mach.h>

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
