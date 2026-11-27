// FieldTapeDriver, from ADR 0004's prototype (research/OP1Driver/), which read and wrote the OP-1 on an iPad Pro
// without a stall (PROBE-NOTES.md, 2026-11-26).
//
// It matches the OP-1's USB device (0x2367:0x0102), not an interface, so the system's composite driver never
// publishes the interfaces iPadOS's camera stack would take. It opens the device, sets its configuration without
// matching interfaces, opens the still image interface and copies its bulk pipes. Then it waits for the app. Each
// transaction sends the command, any data going out, and reads back the data and the response. It logs codes and
// sizes under "FieldTapeDriver:", never names or contents.

#include <os/log.h>
#include <string.h>
#include <time.h>

#include <DriverKit/DriverKit.h>
#include <USBDriverKit/USBDriverKit.h>

#include "FieldTapeDriver.h"
#include "FieldTapeDriverInterface.h"

#define Log(fmt, ...) os_log(OS_LOG_DEFAULT, "FieldTapeDriver: " fmt, ##__VA_ARGS__)

static const uint32_t kTransferSize = 16 << 10;     // libmtp's read and write size
static const uint32_t kFirstReadSize = 512;         // libmtp's first read of each container
// Waiting for the OP-1 to start answering, as after data going out, while it may write to flash. On 2026-11-26 it
// answered 70 ms after a 22 MB SendObject.
static const uint32_t kAnswerTimeoutMs = 30000;
// Once an answer is under way, a read that gets nothing for this long is a stall, which nothing but leaving MTP mode
// recovers (docs/plans/driver-transport.md, decision 4).
static const uint32_t kTransferTimeoutMs = 5000;
static const uint32_t kMaxEmptyReads = 16;          // zero-length packets in a row before the answer counts as broken
static const uint16_t kContainerData = 2;
static const uint16_t kContainerResponse = 3;

struct FieldTapeDriver_IVars {
    IOUSBHostDevice * device;
    IOUSBHostInterface * interface;
    IOUSBHostPipe * bulkIn;
    IOUSBHostPipe * bulkOut;
    IOBufferMemoryDescriptor * buffer;
    bool deviceOpen;
    bool interfaceOpen;
    FieldTapeDriverInfo info;
};

static uint16_t read16(const uint8_t * p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static uint32_t read32(const uint8_t * p) { return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24); }
static void write16(uint8_t * p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
static void write32(uint8_t * p, uint32_t v) { for (int i = 0; i < 4; i++) p[i] = (uint8_t)(v >> (8 * i)); }
static uint64_t now() { return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW); }
static uint32_t microsecondsSince(uint64_t start) { return (uint32_t)((now() - start) / 1000); }

// The OP-1 uses the same USB IDs for MTP mode and for the mass storage device it shows briefly on the way into MTP
// mode, so the driver looks for a still image interface (class 6, subclass 1, protocol 1) before it opens anything,
// and leaves any other device alone (PROBE-NOTES.md, 2026-11-26).
static bool hasStillImageInterface(IOUSBHostDevice * device)
{
    const IOUSBConfigurationDescriptor * configuration = device->CopyConfigurationDescriptor((uint8_t)0);
    if (configuration == nullptr) return false;
    bool found = false;
    const IOUSBInterfaceDescriptor * interface = nullptr;
    while ((interface = IOUSBGetNextInterfaceDescriptor(configuration, (const IOUSBDescriptorHeader *)interface)) != nullptr) {
        if (interface->bInterfaceClass == 6 && interface->bInterfaceSubClass == 1 && interface->bInterfaceProtocol == 1) found = true;
    }
    IOUSBHostFreeDescriptor(configuration);
    return found;
}

// Finds the still image interface with a bulk in and a bulk out pipe, and keeps it in `iv->interface`.
static kern_return_t findInterface(FieldTapeDriver_IVars * iv)
{
    uintptr_t iterator = 0;
    kern_return_t ret = iv->device->CreateInterfaceIterator(&iterator);
    if (ret != kIOReturnSuccess) return ret;
    while (iv->interface == nullptr) {
        IOUSBHostInterface * candidate = nullptr;
        ret = iv->device->CopyInterface(iterator, &candidate);
        if (ret != kIOReturnSuccess || candidate == nullptr) break;
        const IOUSBConfigurationDescriptor * configuration = candidate->CopyConfigurationDescriptor();
        const IOUSBInterfaceDescriptor * descriptor = configuration ? candidate->GetInterfaceDescriptor(configuration) : nullptr;
        uint8_t bulkIn = 0, bulkOut = 0;
        uint16_t maxPacket = 0;
        if (descriptor != nullptr && descriptor->bInterfaceClass == 6) {
            const IOUSBEndpointDescriptor * endpoint = nullptr;
            while ((endpoint = IOUSBGetNextEndpointDescriptor(configuration, descriptor,
                                                              (const IOUSBDescriptorHeader *)endpoint)) != nullptr) {
                if (IOUSBGetEndpointType(endpoint) != kIOUSBEndpointTypeBulk) continue;
                if (IOUSBGetEndpointDirection(endpoint) == kIOUSBEndpointDirectionIn && bulkIn == 0) {
                    bulkIn = endpoint->bEndpointAddress;
                    maxPacket = endpoint->wMaxPacketSize;
                } else if (IOUSBGetEndpointDirection(endpoint) == kIOUSBEndpointDirectionOut && bulkOut == 0) {
                    bulkOut = endpoint->bEndpointAddress;
                }
            }
        }
        if (bulkIn != 0 && bulkOut != 0) {
            iv->info.interfaceNumber = descriptor->bInterfaceNumber;
            iv->info.bulkIn = bulkIn;
            iv->info.bulkOut = bulkOut;
            iv->info.maxPacketSize = maxPacket != 0 ? maxPacket : 512;
            iv->interface = candidate;
        } else {
            OSSafeReleaseNULL(candidate);
        }
        if (configuration != nullptr) IOUSBHostFreeDescriptor(configuration);
    }
    iv->device->DestroyInterfaceIterator(iterator);
    return iv->interface != nullptr ? kIOReturnSuccess : kIOReturnNotFound;
}

// The USB product string, from UTF-16LE to UTF-8, into `name`, which holds `capacity` bytes. Empty if there's none.
static void copyProductName(IOUSBHostDevice * device, uint8_t index, char * name, size_t capacity)
{
    memset(name, 0, capacity);
    if (index == 0) return;
    const IOUSBStringDescriptor * descriptor = device->CopyStringDescriptor(index);
    if (descriptor == nullptr) return;
    size_t out = 0;
    for (size_t i = 2; i + 1 < descriptor->bLength; i += 2) {
        uint16_t unit = (uint16_t)(((const uint8_t *)descriptor)[i] | (((const uint8_t *)descriptor)[i + 1] << 8));
        uint8_t bytes[3];
        size_t count;
        if (unit < 0x80) { bytes[0] = (uint8_t)unit; count = 1; }
        else if (unit < 0x800) { bytes[0] = (uint8_t)(0xC0 | (unit >> 6)); bytes[1] = (uint8_t)(0x80 | (unit & 0x3F)); count = 2; }
        else if (unit >= 0xD800 && unit < 0xE000) { bytes[0] = '?'; count = 1; }   // surrogates aren't expected here
        else { bytes[0] = (uint8_t)(0xE0 | (unit >> 12)); bytes[1] = (uint8_t)(0x80 | ((unit >> 6) & 0x3F)); bytes[2] = (uint8_t)(0x80 | (unit & 0x3F)); count = 3; }
        if (out + count >= capacity) break;
        memcpy(name + out, bytes, count);
        out += count;
    }
    IOUSBHostFreeDescriptor(descriptor);
}

// Opens the device and its MTP interface, and copies the pipes. Sends nothing to the OP-1.
static kern_return_t claim(FieldTapeDriver * driver, FieldTapeDriver_IVars * iv)
{
    const IOUSBDeviceDescriptor * deviceDescriptor = iv->device->CopyDeviceDescriptor();
    if (deviceDescriptor != nullptr) {
        iv->info.idVendor = deviceDescriptor->idVendor;
        iv->info.idProduct = deviceDescriptor->idProduct;
        copyProductName(iv->device, deviceDescriptor->iProduct, iv->info.productName, sizeof(iv->info.productName));
        IOUSBHostFreeDescriptor(deviceDescriptor);
    }
    kern_return_t ret = iv->device->Open(driver, 0, 0);
    if (ret != kIOReturnSuccess) { Log("opening the device failed: 0x%x", ret); return ret; }
    iv->deviceOpen = true;

    const IOUSBConfigurationDescriptor * configuration = iv->device->CopyConfigurationDescriptor((uint8_t)0);
    if (configuration == nullptr) { Log("no configuration descriptor"); return kIOReturnNotFound; }
    uint8_t value = configuration->bConfigurationValue;
    IOUSBHostFreeDescriptor(configuration);
    ret = iv->device->SetConfiguration(value, false);
    if (ret != kIOReturnSuccess) { Log("SetConfiguration(%u) failed: 0x%x", value, ret); return ret; }

    ret = findInterface(iv);
    if (ret != kIOReturnSuccess) { Log("no still image interface with bulk pipes: 0x%x", ret); return ret; }
    ret = iv->interface->Open(driver, 0, nullptr);
    if (ret != kIOReturnSuccess) { Log("opening the interface failed: 0x%x", ret); return ret; }
    iv->interfaceOpen = true;

    ret = iv->interface->CopyPipe(iv->info.bulkIn, &iv->bulkIn);
    if (ret == kIOReturnSuccess) ret = iv->interface->CopyPipe(iv->info.bulkOut, &iv->bulkOut);
    if (ret != kIOReturnSuccess) { Log("copying the pipes failed: 0x%x", ret); return ret; }
    ret = iv->interface->CreateIOBuffer(kIOMemoryDirectionInOut, kTransferSize, &iv->buffer);
    if (ret != kIOReturnSuccess || iv->buffer == nullptr) { Log("creating the buffer failed: 0x%x", ret); return ret != kIOReturnSuccess ? ret : kIOReturnNoMemory; }
    iv->buffer->SetLength(kTransferSize);
    Log("claimed interface %u: bulk in 0x%02x, bulk out 0x%02x, packets of %u bytes",
        iv->info.interfaceNumber, iv->info.bulkIn, iv->info.bulkOut, iv->info.maxPacketSize);
    return kIOReturnSuccess;
}

static void letGo(FieldTapeDriver * driver, FieldTapeDriver_IVars * iv)
{
    if (iv->interfaceOpen) iv->interface->Close(driver, 0);
    if (iv->deviceOpen) iv->device->Close(driver, 0);
    iv->interfaceOpen = false;
    iv->deviceOpen = false;
    OSSafeReleaseNULL(iv->buffer);
    OSSafeReleaseNULL(iv->bulkIn);
    OSSafeReleaseNULL(iv->bulkOut);
    OSSafeReleaseNULL(iv->interface);
    OSSafeReleaseNULL(iv->device);
}

bool FieldTapeDriver::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(FieldTapeDriver_IVars, 1);
    if (ivars == nullptr) return false;
    ivars->info.interfaceVersion = FIELD_TAPE_DRIVER_INTERFACE_VERSION;
    return true;
}

kern_return_t IMPL(FieldTapeDriver, Start)
{
    kern_return_t ret = Start(provider, SUPERDISPATCH);
    if (ret != kIOReturnSuccess) return ret;
    IOUSBHostDevice * device = OSDynamicCast(IOUSBHostDevice, provider);
    if (device == nullptr || !hasStillImageInterface(device)) {
        // Not MTP mode: give the device back, without opening it.
        Log("not an OP-1 in MTP mode, so leaving it alone");
        Stop(provider, SUPERDISPATCH);
        return kIOReturnUnsupported;
    }
    ivars->device = device;
    ivars->device->retain();
    ret = claim(this, ivars);
    if (ret != kIOReturnSuccess) {
        letGo(this, ivars);
        Stop(provider, SUPERDISPATCH);
        return ret;
    }
    // Published only once it can carry transactions, so the app finds it ready.
    RegisterService();
    return kIOReturnSuccess;
}

kern_return_t IMPL(FieldTapeDriver, Stop)
{
    Log("stopping");
    letGo(this, ivars);
    return Stop(provider, SUPERDISPATCH);
}

void FieldTapeDriver::free()
{
    IOSafeDeleteNULL(ivars, FieldTapeDriver_IVars, 1);
    super::free();
}

kern_return_t IMPL(FieldTapeDriver, NewUserClient)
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

void FieldTapeDriver::CopyInfo(void * info)
{
    memcpy(info, &ivars->info, sizeof(FieldTapeDriverInfo));
}

kern_return_t FieldTapeDriver::Transact(const uint8_t * requestBytes, uint64_t requestLength, uint8_t * replyBytes, uint64_t replyCapacity)
{
    if (replyCapacity < FIELD_TAPE_DRIVER_HEADER_SIZE) return kIOReturnBadArgument;
    FieldTapeDriverReply * t = (FieldTapeDriverReply *)replyBytes;
    memset(t, 0, sizeof(*t));
    if (requestLength < FIELD_TAPE_DRIVER_HEADER_SIZE) return t->ioError = kIOReturnBadArgument;
    FieldTapeDriverRequest request;
    memcpy(&request, requestBytes, sizeof(request));
    if (request.commandLength < 12 || request.commandLength > FIELD_TAPE_DRIVER_COMMAND_MAX
        || (request.hasDataOut && FIELD_TAPE_DRIVER_HEADER_SIZE + (uint64_t)request.dataOutLength > requestLength)
        || (request.hasDataOut && 12 + (uint64_t)request.dataOutLength > 0xFFFFFFFFull)) {
        return t->ioError = kIOReturnBadArgument;
    }
    if (ivars->buffer == nullptr || ivars->bulkIn == nullptr || ivars->bulkOut == nullptr) return t->ioError = kIOReturnNotReady;

    const uint8_t * dataOut = requestBytes + FIELD_TAPE_DRIVER_HEADER_SIZE;
    uint8_t * payload = replyBytes + FIELD_TAPE_DRIVER_HEADER_SIZE;
    uint64_t room = replyCapacity - FIELD_TAPE_DRIVER_HEADER_SIZE;
    IOAddressSegment range = {};
    ivars->buffer->GetAddressRange(&range);
    uint8_t * bytes = (uint8_t *)range.address;
    uint16_t code = read16(request.command + 6);
    uint64_t start = now();
    auto finish = [&](kern_return_t error) {
        t->microseconds = microsecondsSince(start);
        t->ioError = error;
        if (error != kIOReturnSuccess) {
            Log("0x%04x failed: 0x%x after %u writes and %u reads, %u of %u bytes back",
                code, error, t->writes, t->reads, t->dataLength, t->dataContainerLength);
        }
        return error;
    };

    // The command.
    memcpy(bytes, request.command, request.commandLength);
    uint32_t transferred = 0;
    kern_return_t ret = ivars->bulkOut->IO(ivars->buffer, request.commandLength, &transferred, kTransferTimeoutMs);
    if (ret == kIOReturnSuccess && transferred != request.commandLength) ret = kIOReturnUnderrun;
    if (ret != kIOReturnSuccess) return finish(ret);

    // The data going out: one data container with the command's code and transaction ID, in 16 KiB writes, the
    // first with the header, then a zero-length packet if the container ends on a packet boundary.
    uint64_t sent = now();
    if (request.hasDataOut) {
        uint32_t total = 12 + request.dataOutLength;
        write32(bytes, total);
        write16(bytes + 4, kContainerData);
        memcpy(bytes + 6, request.command + 6, 6);
        uint32_t fill = 12;
        uint32_t done = 0;
        for (;;) {
            uint32_t left = request.dataOutLength - done;
            uint32_t n = left < kTransferSize - fill ? left : kTransferSize - fill;
            if (n > 0) memcpy(bytes + fill, dataOut + done, n);
            uint32_t length = fill + n;
            transferred = 0;
            ret = ivars->bulkOut->IO(ivars->buffer, length, &transferred, kTransferTimeoutMs);
            t->writes++;
            if (ret == kIOReturnSuccess && transferred != length) ret = kIOReturnUnderrun;
            if (ret != kIOReturnSuccess) return finish(ret);
            done += n;
            fill = 0;
            if (done >= request.dataOutLength) break;
        }
        if (total % ivars->info.maxPacketSize == 0) {
            transferred = 0;
            ret = ivars->bulkOut->IO(ivars->buffer, 0, &transferred, kTransferTimeoutMs);
            t->writes++;
            if (ret != kIOReturnSuccess) return finish(ret);
        }
        sent = now();
        t->sendMicroseconds = microsecondsSince(start);
    }

    // The data container coming back, if there is one, then the response. Each container's first read is 512 bytes,
    // and the rest 16 KiB, as libmtp reads. A read that comes back empty is a zero-length packet.
    uint32_t received = 0;     // bytes of the data container so far, header included
    uint32_t emptyReads = 0;
    for (;;) {
        bool containerStart = t->dataContainerLength == 0 || received >= t->dataContainerLength;
        uint32_t size = containerStart ? kFirstReadSize : kTransferSize;
        uint32_t timeout = t->reads == 0 ? kAnswerTimeoutMs : kTransferTimeoutMs;
        transferred = 0;
        ret = ivars->bulkIn->IO(ivars->buffer, size, &transferred, timeout);
        t->reads++;
        if (ret != kIOReturnSuccess) {
            // Keeps what the failed read got, so the log shows where the OP-1 stopped.
            t->failedReadSize = size;
            t->failedReadBytes = transferred;
            if (!containerStart && transferred > 0 && t->dataLength + (uint64_t)transferred <= room) {
                memcpy(payload + t->dataLength, bytes, transferred);
                t->dataLength += transferred;
            }
            return finish(ret);
        }
        if (transferred == 0) {
            if (++emptyReads > kMaxEmptyReads) return finish(kIOReturnIOError);
            continue;
        }
        emptyReads = 0;
        const uint8_t * chunk = bytes;
        uint32_t chunkLength = transferred;
        if (containerStart) {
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
                if (request.hasDataOut) t->responseMicroseconds = microsecondsSince(sent);
                return finish(kIOReturnSuccess);
            }
            if (type != kContainerData || t->dataContainerLength != 0) return finish(kIOReturnIOError);
            t->dataContainerLength = read32(bytes);
            if (t->dataContainerLength < 12) return finish(kIOReturnIOError);
            chunk += 12;
            chunkLength -= 12;
            received = 12;
        }
        // Data that doesn't fit is read and dropped, so the response still comes and the pipe is left clean.
        uint64_t fits = room - t->dataLength;
        uint32_t copied = chunkLength < fits ? chunkLength : (uint32_t)fits;
        if (copied > 0) memcpy(payload + t->dataLength, chunk, copied);
        t->dataLength += copied;
        received += chunkLength;
    }
}
