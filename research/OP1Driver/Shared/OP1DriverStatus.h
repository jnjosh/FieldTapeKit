// What the driver found, copied to the app through the user client's selector 0. Plain C, so the driver and the app's
// Swift share it. ADR 0004's first question: can a USBDriverKit driver claim the OP-1 in MTP mode on the iPad?

#ifndef OP1DriverStatus_h
#define OP1DriverStatus_h

#include <stdint.h>

#define OP1_DRIVER_STATUS_VERSION 1
#define OP1_DRIVER_DEVICE_INFO_MAX 1024
#define OP1_DRIVER_MESSAGE_MAX 256

// How far Start got. Each stage needs the one before it.
enum {
    OP1DriverStageNone = 0,
    OP1DriverStageStarted = 1,           // Start was called: the driver matched the OP-1
    OP1DriverStageDeviceOpened = 2,      // IOUSBHostDevice::Open worked
    OP1DriverStageConfigured = 3,        // SetConfiguration worked
    OP1DriverStageInterfaceOpened = 4,   // an interface with bulk in and out was opened
    OP1DriverStagePipesCopied = 5,       // its bulk pipes were copied
    OP1DriverStageDeviceInfoRead = 6,    // GetDeviceInfo answered with OK
};

typedef struct {
    uint32_t version;
    uint32_t stage;
    int32_t lastError;                    // the kern_return_t of the step that failed, or 0
    uint16_t idVendor;
    uint16_t idProduct;
    uint8_t configurationValue;
    uint8_t interfaceNumber;
    uint8_t interfaceClass;
    uint8_t interfaceSubClass;
    uint8_t interfaceProtocol;
    uint8_t bulkIn;
    uint8_t bulkOut;
    uint8_t interruptIn;
    uint16_t bulkInMaxPacket;
    uint16_t responseCode;                // GetDeviceInfo's response code
    uint32_t deviceInfoLength;            // the whole data container, header included
    uint32_t deviceInfoReads;             // how many 16 KiB bulk reads the data and response took
    uint32_t deviceInfoMicroseconds;      // from sending the command to the response
    char message[OP1_DRIVER_MESSAGE_MAX]; // what happened, for the log
    uint8_t deviceInfo[OP1_DRIVER_DEVICE_INFO_MAX]; // the data container's first bytes, header included
} OP1DriverStatus;

// Selector 1: one MTP transaction with no data-out phase. The structure input is the command container. The
// structure output must be larger than 4 KiB, so it arrives as a memory descriptor. It starts with an
// OP1DriverTransaction, and the data phase's payload, without its container header, follows at
// OP1_DRIVER_TRANSACTION_DATA_OFFSET. The driver reads the bulk pipe 16 KiB at a time, as libmtp does (ADR 0004).
#define OP1_DRIVER_TRANSACTION_DATA_OFFSET 64

typedef struct {
    int32_t ioError;              // the kern_return_t of the step that failed, or 0
    uint32_t dataLength;          // payload bytes after OP1_DRIVER_TRANSACTION_DATA_OFFSET
    uint32_t dataContainerLength; // the data container's length, header included, or 0 with no data phase
    uint16_t responseCode;        // 0 if no response came
    uint16_t responseParameterCount;
    uint32_t responseParameters[5];
    uint32_t reads;               // bulk reads, each of up to 16 KiB
    uint32_t microseconds;        // from sending the command to the response, or to the failure
    uint32_t failedReadSize;      // what the bulk read that failed asked for, or 0
    uint32_t failedReadBytes;     // what it got before it failed, which is kept in the data
    uint32_t writes;              // bulk writes of the data phase going out, selector 4 only
    uint32_t sendMicroseconds;    // from sending the command to the end of the data going out, selector 4 only
    uint32_t responseMicroseconds; // from the end of the data going out to the response, selector 4 only
} OP1DriverTransaction;

_Static_assert(sizeof(OP1DriverTransaction) <= OP1_DRIVER_TRANSACTION_DATA_OFFSET, "the header must fit before the data");

// Selector 4: one MTP transaction with a data phase going out, as SendObjectInfo and SendObject have. The structure
// input starts with an OP1DriverSend, and the data, without a container header, follows at
// OP1_DRIVER_SEND_DATA_OFFSET. The driver sends the command, then a data container in 16 KiB writes, with a
// zero-length packet when the container is a multiple of 512 bytes, as libmtp does. It waits up to 60 s for the
// response, since the OP-1 may write to flash first. The output is as for selector 1.
#define OP1_DRIVER_SEND_DATA_OFFSET 64

typedef struct {
    uint32_t commandLength;
    uint32_t dataLength;
    uint8_t command[32];          // the command container: 12 bytes and up to 5 parameters
} OP1DriverSend;

// Selector 2: recovery after a stalled transaction, with only standard USB and PTP requests. The structure input is
// two uint32_t: the stalled transaction's ID, then the level, 1 or 2. The structure output is an OP1DriverRecovery.
// In order:
// 1. abort what's pending on both bulk pipes,
// 2. clear both endpoints (CLEAR_FEATURE ENDPOINT_HALT),
// 3. PTP's Cancel Request (class request 0x64) for the transaction,
// 4. PTP's Get Device Status (0x67) until it answers OK (0x2001), up to 50 times, 100 ms apart,
// 5. at level 2 only: PTP's Device Reset Request (class request 0x66), which ends the session, then Get Device Status
//    again until OK,
// 6. read the bulk in pipe until it's quiet for 200 ms, and count what was left in it.
// Selector 3: the size of the first bulk read of each container, a uint32_t from 512 to 16384, a multiple of 512.
// The rest are 16 KiB. libmtp reads 512 bytes first, which puts every later read 512 bytes off the 16 KiB
// boundaries the stalls have ended on (PROBE-NOTES.md, 2026-11-26). The default is 16384.

typedef struct {
    int32_t abortIn;
    int32_t abortOut;
    int32_t clearIn;
    int32_t clearOut;
    int32_t cancel;              // the Cancel Request's kern_return_t
    int32_t status;              // the last Get Device Status's kern_return_t
    int32_t deviceReset;         // the Device Reset Request's kern_return_t, or 0 at level 1
    uint16_t statusCode;         // the last Get Device Status's code: 0x2001 is OK, 0x2019 busy
    uint16_t statusPolls;
    uint32_t drainedBytes;
    uint32_t drainedReads;
    uint32_t microseconds;
} OP1DriverRecovery;

#endif
