// The interface between FieldTapeDriver, the USBDriverKit driver for the OP-1 Field in MTP mode, and FieldTapeKit's
// transport for it (ADR 0004, docs/plans/driver-transport.md). Plain C, so the driver's C++ and FieldTapeKit's Swift
// share one definition. The driver's source is in Driver/FieldTapeDriver/, and an app embeds it.
//
// The app finds the driver's service by name, opens it with IOServiceOpen, and makes IOConnectCallStructMethod calls:
// - Selector 0 copies out a FieldTapeDriverInfo.
// - Selector 1 is one MTP transaction. Its input is a FieldTapeDriverRequest, then any data going out, from
//   FIELD_TAPE_DRIVER_HEADER_SIZE. Its output is a FieldTapeDriverReply, then the data that came back, from
//   FIELD_TAPE_DRIVER_HEADER_SIZE. The output must be larger than 4 KiB, so that the driver gets it as memory it maps.
//
// The driver sends nothing by itself. It reads the way libmtp does, which stopped the OP-1's stall (PROBE-NOTES.md,
// 2026-11-26): 512 bytes at the start of each container, 16 KiB after. It sends data in 16 KiB writes, with a
// zero-length packet when the container ends on a packet boundary.

#ifndef FieldTapeDriverInterface_h
#define FieldTapeDriverInterface_h

#include <stdint.h>

// The app's side, which only FieldTapeKit uses. It declares plain C functions, so the driver can include it too.
#include "FieldTapeDriverClient.h"

/// Changes whenever the layout or meaning of anything here does, so a transport can refuse a driver it doesn't match.
#define FIELD_TAPE_DRIVER_INTERFACE_VERSION 1
/// The name the driver's service is published under, for IOServiceNameMatching.
#define FIELD_TAPE_DRIVER_SERVICE_NAME "FieldTapeDriver"
/// Where the data starts, after the request or the reply.
#define FIELD_TAPE_DRIVER_HEADER_SIZE 128
/// The longest command container: its 12-byte header and up to 5 parameters.
#define FIELD_TAPE_DRIVER_COMMAND_MAX 32

enum {
    FieldTapeDriverSelectorInfo = 0,
    FieldTapeDriverSelectorTransact = 1,
};

/// What the driver claimed. Selector 0's output.
typedef struct {
    uint32_t interfaceVersion; // FIELD_TAPE_DRIVER_INTERFACE_VERSION of the driver
    uint16_t idVendor;
    uint16_t idProduct;
    uint8_t interfaceNumber;
    uint8_t bulkIn;
    uint8_t bulkOut;
    uint8_t reserved;
    uint16_t maxPacketSize;    // the bulk pipes' packet size
    uint16_t reserved2;
} FieldTapeDriverInfo;

/// One MTP transaction, at the start of selector 1's input.
typedef struct {
    uint32_t commandLength;                     // 12 to FIELD_TAPE_DRIVER_COMMAND_MAX
    uint32_t hasDataOut;                        // 1 if there's a data phase going out, which may be empty
    uint32_t dataOutLength;                     // the data's length, without a container header
    uint8_t command[FIELD_TAPE_DRIVER_COMMAND_MAX]; // the command container
} FieldTapeDriverRequest;

/// What happened, at the start of selector 1's output.
///
/// The transaction worked if `ioError` is 0 and there's a response code. If `dataLength` is less than
/// `dataContainerLength` minus its 12-byte header, the data didn't fit the output. The driver read and dropped the
/// rest, so the pipe is left clean, and the transaction can be sent again with room for it.
typedef struct {
    int32_t ioError;              // the kern_return_t of the USB transfer that failed, or 0
    uint32_t dataLength;          // bytes of data after FIELD_TAPE_DRIVER_HEADER_SIZE
    uint32_t dataContainerLength; // the data container's length, header included, or 0 with no data phase coming back
    uint16_t responseCode;        // 0 if no response came
    uint16_t responseParameterCount;
    uint32_t responseParameters[5];
    uint32_t reads;               // bulk reads
    uint32_t writes;              // bulk writes of the data going out
    uint32_t microseconds;        // from sending the command to the response, or to the failure
    uint32_t sendMicroseconds;    // from sending the command to the end of the data going out
    uint32_t responseMicroseconds; // from the end of the data going out to the response
    uint32_t failedReadSize;      // what the bulk read that failed asked for, or 0
    uint32_t failedReadBytes;     // what it got before it failed, which is kept in the data
} FieldTapeDriverReply;

_Static_assert(sizeof(FieldTapeDriverRequest) <= FIELD_TAPE_DRIVER_HEADER_SIZE, "the request must fit before the data");
_Static_assert(sizeof(FieldTapeDriverReply) <= FIELD_TAPE_DRIVER_HEADER_SIZE, "the reply must fit before the data");

#endif
