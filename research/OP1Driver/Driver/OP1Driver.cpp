// ADR 0004's prototype, first question: can a USBDriverKit driver claim the OP-1 in MTP mode on the iPad?
//
// The driver matches the OP-1's USB device (0x2367:0x0102), not an interface, so the system's composite driver never
// publishes the interfaces that iPadOS's camera stack would take. It opens the device, sets its configuration without
// matching interfaces, and opens the interface with bulk pipes. Then it sends one GetDeviceInfo, which changes nothing
// on the OP-1, and reads the answer 16 KiB at a time, as libmtp does. Everything it finds goes in an OP1DriverStatus
// for the app, and in the log, under "OP1Driver:".

#include <os/log.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#include <DriverKit/DriverKit.h>
#include <USBDriverKit/USBDriverKit.h>

#include "OP1Driver.h"
#include "OP1DriverStatus.h"

#define Log(fmt, ...) os_log(OS_LOG_DEFAULT, "OP1Driver: " fmt, ##__VA_ARGS__)

static const uint32_t kReadSize = 16 << 10;   // libmtp's host read size, the one that doesn't stall
static const uint32_t kTimeoutMs = 5000;
// After the data going out, the OP-1 may write to flash before it answers. Step 1 of docs/plans/driver-transport.md
// measures how long it takes.
static const uint32_t kResponseTimeoutMs = 60000;
static const uint32_t kMaxPacket = 512;
static const uint16_t kGetDeviceInfo = 0x1001;
static const uint16_t kResponseOK = 0x2001;
static const uint16_t kContainerCommand = 1;
static const uint16_t kContainerData = 2;
static const uint16_t kContainerResponse = 3;

struct OP1Driver_IVars {
    IOUSBHostDevice * device;
    IOUSBHostInterface * interface;
    IOUSBHostPipe * bulkIn;
    IOUSBHostPipe * bulkOut;
    bool deviceOpen;
    bool interfaceOpen;
    IOBufferMemoryDescriptor * readBuffer;
    uint32_t firstReadSize;
    OP1DriverStatus status;
};

static uint16_t read16(const uint8_t * p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static uint32_t read32(const uint8_t * p) { return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24); }
static void write16(uint8_t * p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
static void write32(uint8_t * p, uint32_t v) { for (int i = 0; i < 4; i++) p[i] = (uint8_t)(v >> (8 * i)); }

// Records why a step failed, or what happened, and logs it.
static kern_return_t note(OP1DriverStatus & s, kern_return_t error, const char * format, ...) __printflike(3, 4);
static kern_return_t note(OP1DriverStatus & s, kern_return_t error, const char * format, ...)
{
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(s.message, sizeof(s.message), format, arguments);
    va_end(arguments);
    s.lastError = error;
    Log("stage %u, error 0x%x: %{public}s", s.stage, error, s.message);
    return error;
}

// The OP-1 uses the same USB IDs for MTP mode and for the mass storage device it shows briefly on the way into MTP
// mode, so the driver checks for a still image interface (class 6, subclass 1, protocol 1) before it opens anything,
// and leaves any other device alone (PROBE-NOTES.md, 2026-11-26).
static bool hasStillImageInterface(IOUSBHostDevice * device)
{
    const IOUSBConfigurationDescriptor * configuration = device->CopyConfigurationDescriptor((uint8_t)0);
    if (configuration == nullptr) return false;
    bool found = false;
    const IOUSBInterfaceDescriptor * interface = nullptr;
    while ((interface = IOUSBGetNextInterfaceDescriptor(configuration, (const IOUSBDescriptorHeader *)interface)) != nullptr) {
        Log("configuration has interface %u: class 0x%02x/0x%02x/0x%02x", interface->bInterfaceNumber,
            interface->bInterfaceClass, interface->bInterfaceSubClass, interface->bInterfaceProtocol);
        if (interface->bInterfaceClass == 6 && interface->bInterfaceSubClass == 1 && interface->bInterfaceProtocol == 1) found = true;
    }
    IOUSBHostFreeDescriptor(configuration);
    return found;
}

static kern_return_t findBulkInterface(OP1Driver * driver, OP1Driver_IVars * iv)
{
    OP1DriverStatus & s = iv->status;
    uintptr_t iterator = 0;
    kern_return_t ret = iv->device->CreateInterfaceIterator(&iterator);
    if (ret != kIOReturnSuccess) return note(s, ret, "CreateInterfaceIterator failed");

    while (iv->interface == nullptr) {
        IOUSBHostInterface * candidate = nullptr;
        ret = iv->device->CopyInterface(iterator, &candidate);
        if (ret != kIOReturnSuccess || candidate == nullptr) break;

        const IOUSBConfigurationDescriptor * configuration = candidate->CopyConfigurationDescriptor();
        const IOUSBInterfaceDescriptor * descriptor = configuration ? candidate->GetInterfaceDescriptor(configuration) : nullptr;
        uint8_t bulkIn = 0, bulkOut = 0, interruptIn = 0;
        uint16_t bulkInMaxPacket = 0;
        if (descriptor != nullptr) {
            const IOUSBEndpointDescriptor * endpoint = nullptr;
            while ((endpoint = IOUSBGetNextEndpointDescriptor(configuration, descriptor,
                                                              (const IOUSBDescriptorHeader *)endpoint)) != nullptr) {
                uint8_t type = IOUSBGetEndpointType(endpoint);
                uint8_t direction = IOUSBGetEndpointDirection(endpoint);
                if (type == kIOUSBEndpointTypeBulk && direction == kIOUSBEndpointDirectionIn && bulkIn == 0) {
                    bulkIn = endpoint->bEndpointAddress;
                    bulkInMaxPacket = endpoint->wMaxPacketSize;
                } else if (type == kIOUSBEndpointTypeBulk && direction == kIOUSBEndpointDirectionOut && bulkOut == 0) {
                    bulkOut = endpoint->bEndpointAddress;
                } else if (type == kIOUSBEndpointTypeInterrupt && direction == kIOUSBEndpointDirectionIn) {
                    interruptIn = endpoint->bEndpointAddress;
                }
            }
            Log("interface %u: class 0x%02x/0x%02x/0x%02x, bulk in 0x%02x, bulk out 0x%02x, interrupt in 0x%02x",
                descriptor->bInterfaceNumber, descriptor->bInterfaceClass, descriptor->bInterfaceSubClass,
                descriptor->bInterfaceProtocol, bulkIn, bulkOut, interruptIn);
        }
        if (descriptor != nullptr && descriptor->bInterfaceClass == 6 && bulkIn != 0 && bulkOut != 0) {
            s.interfaceNumber = descriptor->bInterfaceNumber;
            s.interfaceClass = descriptor->bInterfaceClass;
            s.interfaceSubClass = descriptor->bInterfaceSubClass;
            s.interfaceProtocol = descriptor->bInterfaceProtocol;
            s.bulkIn = bulkIn;
            s.bulkOut = bulkOut;
            s.interruptIn = interruptIn;
            s.bulkInMaxPacket = bulkInMaxPacket;
            iv->interface = candidate;
        } else {
            OSSafeReleaseNULL(candidate);
        }
        if (configuration != nullptr) IOUSBHostFreeDescriptor(configuration);
    }
    iv->device->DestroyInterfaceIterator(iterator);
    if (iv->interface == nullptr) return note(s, kIOReturnNotFound, "no interface has a bulk in and a bulk out pipe");
    return kIOReturnSuccess;
}

// One GetDeviceInfo, outside a session, read back 16 KiB at a time.
static kern_return_t getDeviceInfo(OP1Driver_IVars * iv)
{
    OP1DriverStatus & s = iv->status;
    IOBufferMemoryDescriptor * buffer = nullptr;
    kern_return_t ret = iv->interface->CreateIOBuffer(kIOMemoryDirectionInOut, kReadSize, &buffer);
    if (ret != kIOReturnSuccess || buffer == nullptr) return note(s, ret, "CreateIOBuffer failed");
    buffer->SetLength(kReadSize);
    IOAddressSegment range = {};
    buffer->GetAddressRange(&range);
    uint8_t * bytes = (uint8_t *)range.address;

    uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    write32(bytes, 12);
    write16(bytes + 4, kContainerCommand);
    write16(bytes + 6, kGetDeviceInfo);
    write32(bytes + 8, 0);
    uint32_t transferred = 0;
    ret = iv->bulkOut->IO(buffer, 12, &transferred, kTimeoutMs);
    if (ret != kIOReturnSuccess) {
        OSSafeReleaseNULL(buffer);
        return note(s, ret, "sending GetDeviceInfo failed after %u bytes", transferred);
    }

    // The data container, then the response container. A read that comes back empty is a zero-length packet.
    uint32_t dataLength = 0, received = 0;
    bool haveResponse = false;
    while (!haveResponse && s.deviceInfoReads < 64) {
        ret = iv->bulkIn->IO(buffer, kReadSize, &transferred, kTimeoutMs);
        s.deviceInfoReads++;
        if (ret != kIOReturnSuccess) {
            OSSafeReleaseNULL(buffer);
            return note(s, ret, "bulk read %u failed after %u of %u bytes", s.deviceInfoReads, received, dataLength);
        }
        if (transferred == 0) continue;
        if (dataLength == 0 || received >= dataLength) {
            // The start of a container.
            if (transferred < 12) {
                OSSafeReleaseNULL(buffer);
                return note(s, kIOReturnUnderrun, "a container of only %u bytes", transferred);
            }
            uint32_t length = read32(bytes);
            uint16_t type = read16(bytes + 4);
            if (type == kContainerResponse) {
                s.responseCode = read16(bytes + 6);
                haveResponse = true;
                break;
            }
            if (type != kContainerData) {
                OSSafeReleaseNULL(buffer);
                return note(s, kIOReturnBadArgument, "a container of type %u", type);
            }
            dataLength = length;
            received = 0;
            s.deviceInfoLength = length;
        }
        if (received < OP1_DRIVER_DEVICE_INFO_MAX) {
            uint32_t room = OP1_DRIVER_DEVICE_INFO_MAX - received;
            memcpy(s.deviceInfo + received, bytes, transferred < room ? transferred : room);
        }
        received += transferred;
    }
    s.deviceInfoMicroseconds = (uint32_t)((clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - start) / 1000);
    OSSafeReleaseNULL(buffer);
    if (!haveResponse) return note(s, kIOReturnTimeout, "no response container after %u reads", s.deviceInfoReads);
    if (s.responseCode != kResponseOK) return note(s, kIOReturnError, "GetDeviceInfo answered 0x%04x", s.responseCode);
    return kIOReturnSuccess;
}

static void claim(OP1Driver * driver, OP1Driver_IVars * iv, IOService * provider)
{
    OP1DriverStatus & s = iv->status;
    iv->device = OSDynamicCast(IOUSBHostDevice, provider);
    if (iv->device == nullptr) { note(s, kIOReturnUnsupported, "the provider isn't an IOUSBHostDevice"); return; }
    iv->device->retain();

    const IOUSBDeviceDescriptor * deviceDescriptor = iv->device->CopyDeviceDescriptor();
    if (deviceDescriptor != nullptr) {
        s.idVendor = deviceDescriptor->idVendor;
        s.idProduct = deviceDescriptor->idProduct;
        IOUSBHostFreeDescriptor(deviceDescriptor);
    }

    kern_return_t ret = iv->device->Open(driver, 0, 0);
    if (ret != kIOReturnSuccess) { note(s, ret, "IOUSBHostDevice::Open failed"); return; }
    iv->deviceOpen = true;
    s.stage = OP1DriverStageDeviceOpened;

    const IOUSBConfigurationDescriptor * configuration = iv->device->CopyConfigurationDescriptor((uint8_t)0);
    if (configuration == nullptr) { note(s, kIOReturnNotFound, "no configuration descriptor"); return; }
    s.configurationValue = configuration->bConfigurationValue;
    IOUSBHostFreeDescriptor(configuration);
    ret = iv->device->SetConfiguration(s.configurationValue, false);
    if (ret != kIOReturnSuccess) { note(s, ret, "SetConfiguration(%u) failed", s.configurationValue); return; }
    s.stage = OP1DriverStageConfigured;

    if (findBulkInterface(driver, iv) != kIOReturnSuccess) return;
    ret = iv->interface->Open(driver, 0, nullptr);
    if (ret != kIOReturnSuccess) { note(s, ret, "IOUSBHostInterface::Open failed"); return; }
    iv->interfaceOpen = true;
    s.stage = OP1DriverStageInterfaceOpened;

    ret = iv->interface->CopyPipe(s.bulkIn, &iv->bulkIn);
    if (ret == kIOReturnSuccess) ret = iv->interface->CopyPipe(s.bulkOut, &iv->bulkOut);
    if (ret != kIOReturnSuccess) { note(s, ret, "CopyPipe failed"); return; }
    s.stage = OP1DriverStagePipesCopied;
    ret = iv->interface->CreateIOBuffer(kIOMemoryDirectionInOut, kReadSize, &iv->readBuffer);
    if (ret != kIOReturnSuccess) { note(s, ret, "CreateIOBuffer for transactions failed"); return; }
    iv->readBuffer->SetLength(kReadSize);

    if (getDeviceInfo(iv) != kIOReturnSuccess) return;
    s.stage = OP1DriverStageDeviceInfoRead;
    note(s, kIOReturnSuccess, "GetDeviceInfo answered OK: %u bytes in %u reads, %u us",
         s.deviceInfoLength, s.deviceInfoReads, s.deviceInfoMicroseconds);
}

bool OP1Driver::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(OP1Driver_IVars, 1);
    if (ivars == nullptr) return false;
    ivars->status.version = OP1_DRIVER_STATUS_VERSION;
    ivars->firstReadSize = kReadSize;
    return true;
}

kern_return_t IMPL(OP1Driver, Start)
{
    kern_return_t ret = Start(provider, SUPERDISPATCH);
    if (ret != kIOReturnSuccess) {
        Log("super Start failed: 0x%x", ret);
        return ret;
    }
    IOUSBHostDevice * device = OSDynamicCast(IOUSBHostDevice, provider);
    if (device == nullptr || !hasStillImageInterface(device)) {
        // Not MTP mode: give the device back, without opening it or sending anything.
        Log("Start: not an OP-1 in MTP mode, so leaving it alone");
        Stop(provider, SUPERDISPATCH);
        return kIOReturnUnsupported;
    }
    ivars->status.stage = OP1DriverStageStarted;
    Log("Start: matched the OP-1");
    claim(this, ivars, provider);
    // Registered however far it got, so the app can read the status.
    RegisterService();
    return kIOReturnSuccess;
}

kern_return_t IMPL(OP1Driver, Stop)
{
    Log("Stop");
    if (ivars->interfaceOpen) ivars->interface->Close(this, 0);
    if (ivars->deviceOpen) ivars->device->Close(this, 0);
    ivars->interfaceOpen = false;
    ivars->deviceOpen = false;
    OSSafeReleaseNULL(ivars->readBuffer);
    OSSafeReleaseNULL(ivars->bulkIn);
    OSSafeReleaseNULL(ivars->bulkOut);
    OSSafeReleaseNULL(ivars->interface);
    OSSafeReleaseNULL(ivars->device);
    return Stop(provider, SUPERDISPATCH);
}

void OP1Driver::free()
{
    IOSafeDeleteNULL(ivars, OP1Driver_IVars, 1);
    super::free();
}

kern_return_t IMPL(OP1Driver, NewUserClient)
{
    IOService * client = nullptr;
    kern_return_t ret = Create(this, "UserClientProperties", &client);
    if (ret != kIOReturnSuccess) {
        Log("creating the user client failed: 0x%x", ret);
        return ret;
    }
    *userClient = OSDynamicCast(IOUserClient, client);
    if (*userClient == nullptr) {
        client->release();
        return kIOReturnError;
    }
    return kIOReturnSuccess;
}

void OP1Driver::CopyStatus(void * status)
{
    memcpy(status, &ivars->status, sizeof(OP1DriverStatus));
}

void OP1Driver::Recover(uint32_t transactionID, uint32_t level, void * output)
{
    OP1DriverRecovery * r = (OP1DriverRecovery *)output;
    memset(r, 0, sizeof(*r));
    uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    if (ivars->bulkIn == nullptr || ivars->bulkOut == nullptr || ivars->readBuffer == nullptr) {
        r->status = kIOReturnNotReady;
        return;
    }
    r->abortIn = ivars->bulkIn->Abort(kIOUSBAbortSynchronous, kIOReturnAborted, this);
    r->abortOut = ivars->bulkOut->Abort(kIOUSBAbortSynchronous, kIOReturnAborted, this);
    r->clearIn = ivars->bulkIn->ClearStall(true);
    r->clearOut = ivars->bulkOut->ClearStall(true);

    IOBufferMemoryDescriptor * control = nullptr;
    r->cancel = ivars->interface->CreateIOBuffer(kIOMemoryDirectionInOut, 64, &control);
    if (r->cancel == kIOReturnSuccess && control != nullptr) {
        control->SetLength(64);
        IOAddressSegment range = {};
        control->GetAddressRange(&range);
        uint8_t * bytes = (uint8_t *)range.address;
        uint16_t transferred = 0;
        uint16_t interfaceNumber = ivars->status.interfaceNumber;

        // Cancel Request: host to device, class, interface. The data is the cancellation code 0x4001, then the
        // transaction ID.
        write16(bytes, 0x4001);
        write32(bytes + 2, transactionID);
        r->cancel = ivars->interface->DeviceRequest(0x21, 0x64, 0, interfaceNumber, 6, control, &transferred, kTimeoutMs);

        // Get Device Status: device to host, class, interface. The answer is its length, then a PTP response code.
        auto pollStatus = [&]() {
            for (uint16_t polls = 0; polls < 50; polls++) {
                memset(bytes, 0, 64);
                transferred = 0;
                r->status = ivars->interface->DeviceRequest(0xA1, 0x67, 0, interfaceNumber, 64, control, &transferred, kTimeoutMs);
                r->statusPolls++;
                r->statusCode = (r->status == kIOReturnSuccess && transferred >= 4) ? read16(bytes + 2) : 0;
                if (r->statusCode == kResponseOK) break;
                IOSleep(100);
            }
        };
        pollStatus();

        if (level >= 2) {
            // Device Reset Request: host to device, class, interface, no data. It ends the session.
            transferred = 0;
            r->deviceReset = ivars->interface->DeviceRequest(0x21, 0x66, 0, interfaceNumber, 0, nullptr, &transferred, kTimeoutMs);
            pollStatus();
        }
    }
    OSSafeReleaseNULL(control);

    // Whatever the OP-1 still had queued for the stalled transaction.
    IOAddressSegment range = {};
    ivars->readBuffer->GetAddressRange(&range);
    for (int i = 0; i < 4096; i++) {
        uint32_t transferred = 0;
        kern_return_t ret = ivars->bulkIn->IO(ivars->readBuffer, kReadSize, &transferred, 200);
        if (ret != kIOReturnSuccess) {
            if (ret != kIOReturnTimeout) Log("draining ended with 0x%x", ret);
            ivars->bulkIn->Abort(kIOUSBAbortSynchronous, kIOReturnAborted, this);
            break;
        }
        r->drainedReads++;
        r->drainedBytes += transferred;
    }
    r->microseconds = (uint32_t)((clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - start) / 1000);
    Log("recovery level %u, reset 0x%x", level, r->deviceReset);
    Log("recovery for transaction %u: abort 0x%x/0x%x, clear 0x%x/0x%x, cancel 0x%x, status 0x%x code 0x%04x after %u polls, drained %u bytes in %u reads, %u us",
        transactionID, r->abortIn, r->abortOut, r->clearIn, r->clearOut, r->cancel, r->status, r->statusCode,
        r->statusPolls, r->drainedBytes, r->drainedReads, r->microseconds);
}

bool OP1Driver::SetFirstReadSize(uint32_t size)
{
    if (size < 512 || size > kReadSize || size % 512 != 0) return false;
    ivars->firstReadSize = size;
    Log("first read of each container: %u bytes", size);
    return true;
}

kern_return_t OP1Driver::Transact(const uint8_t * command, uint32_t commandLength, bool hasDataOut, const uint8_t * dataOut,
                                  uint64_t dataOutLength, uint8_t * output, uint64_t capacity)
{
    OP1DriverTransaction * t = (OP1DriverTransaction *)output;
    memset(t, 0, sizeof(*t));
    if (ivars->readBuffer == nullptr || ivars->bulkIn == nullptr || ivars->bulkOut == nullptr) return t->ioError = kIOReturnNotReady;
    if (commandLength < 12 || commandLength > kReadSize || capacity < OP1_DRIVER_TRANSACTION_DATA_OFFSET) return t->ioError = kIOReturnBadArgument;
    uint8_t * payload = output + OP1_DRIVER_TRANSACTION_DATA_OFFSET;
    uint64_t room = capacity - OP1_DRIVER_TRANSACTION_DATA_OFFSET;

    IOAddressSegment range = {};
    ivars->readBuffer->GetAddressRange(&range);
    uint8_t * bytes = (uint8_t *)range.address;
    uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    auto finish = [&](kern_return_t error) {
        t->microseconds = (uint32_t)((clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - start) / 1000);
        t->ioError = error;
        if (error != kIOReturnSuccess) {
            Log("transaction 0x%04x failed: 0x%x after %u reads, %u of %u bytes",
                read16(command + 6), error, t->reads, t->dataLength, t->dataContainerLength);
        }
        return error;
    };

    memcpy(bytes, command, commandLength);
    uint32_t transferred = 0;
    kern_return_t ret = ivars->bulkOut->IO(ivars->readBuffer, commandLength, &transferred, kTimeoutMs);
    if (ret != kIOReturnSuccess) return finish(ret);

    // The data going out: a data container with the command's code and transaction ID, in 16 KiB writes, the first
    // with the header, then a zero-length packet if the container ends on a packet boundary.
    uint64_t sent = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    if (hasDataOut) {
        uint64_t total = 12 + dataOutLength;
        if (total > 0xFFFFFFFFull || (dataOutLength > 0 && dataOut == nullptr)) return finish(kIOReturnBadArgument);
        write32(bytes, (uint32_t)total);
        write16(bytes + 4, kContainerData);
        memcpy(bytes + 6, command + 6, 6);
        uint32_t fill = 12;
        uint64_t done = 0;
        for (;;) {
            uint64_t left = dataOutLength - done;
            uint32_t n = left < (uint64_t)(kReadSize - fill) ? (uint32_t)left : kReadSize - fill;
            if (n > 0) memcpy(bytes + fill, dataOut + done, n);
            uint32_t length = fill + n;
            transferred = 0;
            ret = ivars->bulkOut->IO(ivars->readBuffer, length, &transferred, kTimeoutMs);
            t->writes++;
            if (ret == kIOReturnSuccess && transferred != length) ret = kIOReturnUnderrun;
            if (ret != kIOReturnSuccess) {
                Log("data out failed: 0x%x at write %u, %u of %u bytes, after %llu of %llu bytes of data",
                    ret, t->writes, transferred, length, done, dataOutLength);
                return finish(ret);
            }
            done += n;
            fill = 0;
            if (done >= dataOutLength) break;
        }
        if (total % kMaxPacket == 0) {
            transferred = 0;
            ret = ivars->bulkOut->IO(ivars->readBuffer, 0, &transferred, kTimeoutMs);
            t->writes++;
            if (ret != kIOReturnSuccess) {
                Log("the zero-length packet after the data failed: 0x%x", ret);
                return finish(ret);
            }
        }
        sent = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
        t->sendMicroseconds = (uint32_t)((sent - start) / 1000);
    }

    // The data container if there is one, then the response. A read that comes back empty is a zero-length packet.
    uint32_t received = 0;   // bytes of the data container, header included
    while (t->reads < 0x100000) {
        bool containerStart = t->dataContainerLength == 0 || received >= t->dataContainerLength;
        uint32_t size = containerStart ? ivars->firstReadSize : kReadSize;
        transferred = 0;
        uint32_t timeout = hasDataOut && t->reads == 0 ? kResponseTimeoutMs : kTimeoutMs;
        ret = ivars->bulkIn->IO(ivars->readBuffer, size, &transferred, timeout);
        t->reads++;
        if (ret != kIOReturnSuccess) {
            // Keep what the failed read got, so the log shows where in the data the OP-1 stopped.
            t->failedReadSize = size;
            t->failedReadBytes = transferred;
            if (!containerStart && transferred > 0 && t->dataLength + (uint64_t)transferred <= room) {
                memcpy(payload + t->dataLength, bytes, transferred);
                t->dataLength += transferred;
            }
            return finish(ret);
        }
        if (transferred == 0) continue;
        const uint8_t * chunk = bytes;
        uint32_t chunkLength = transferred;
        if (t->dataContainerLength == 0 || received >= t->dataContainerLength) {
            if (transferred < 12) return finish(kIOReturnUnderrun);
            uint16_t type = read16(bytes + 4);
            if (type == kContainerResponse) {
                uint32_t length = read32(bytes);
                t->responseCode = read16(bytes + 6);
                uint32_t count = length >= 12 ? (length - 12) / 4 : 0;
                if (count > 5) count = 5;
                t->responseParameterCount = (uint16_t)count;
                for (uint32_t i = 0; i < count && 12 + 4 * i + 4 <= transferred; i++) {
                    t->responseParameters[i] = read32(bytes + 12 + 4 * i);
                }
                if (hasDataOut) t->responseMicroseconds = (uint32_t)((clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - sent) / 1000);
                return finish(kIOReturnSuccess);
            }
            if (type != kContainerData) return finish(kIOReturnBadArgument);
            t->dataContainerLength = read32(bytes);
            received = 0;
            chunk += 12;
            chunkLength -= 12;
            received = 12;
        }
        if (t->dataLength + (uint64_t)chunkLength > room) return finish(kIOReturnNoSpace);
        memcpy(payload + t->dataLength, chunk, chunkLength);
        t->dataLength += chunkLength;
        received += chunkLength;
    }
    return finish(kIOReturnTimeout);
}
