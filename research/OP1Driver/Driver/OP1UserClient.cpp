#include <os/log.h>
#include <string.h>

#include <DriverKit/DriverKit.h>
#include <DriverKit/OSData.h>

#include "OP1Driver.h"
#include "OP1UserClient.h"
#include "OP1DriverStatus.h"

#define Log(fmt, ...) os_log(OS_LOG_DEFAULT, "OP1Driver: user client: " fmt, ##__VA_ARGS__)

struct OP1UserClient_IVars {
    OP1Driver * driver;
};

// Selector 1. The command comes in as structure input, and the answer goes to the caller's output buffer, which is
// larger than 4 KiB, so it arrives as a memory descriptor and is mapped here.
static kern_return_t transact(OP1Driver * driver, IOUserClientMethodArguments * arguments)
{
    if (arguments->structureInput == nullptr || arguments->structureOutputDescriptor == nullptr) return kIOReturnBadArgument;
    IOMemoryMap * map = nullptr;
    kern_return_t ret = arguments->structureOutputDescriptor->CreateMapping(0, 0, 0, 0, 0, &map);
    if (ret != kIOReturnSuccess || map == nullptr) {
        Log("mapping the output failed: 0x%x", ret);
        return ret != kIOReturnSuccess ? ret : kIOReturnNoMemory;
    }
    ret = driver->Transact((const uint8_t *)arguments->structureInput->getBytesNoCopy(),
                           (uint32_t)arguments->structureInput->getLength(), false, nullptr, 0,
                           (uint8_t *)map->GetAddress(), map->GetLength());
    map->release();
    // The transaction's own error is in its header, so the call itself succeeds once the output was written.
    (void)ret;
    return kIOReturnSuccess;
}

// Selector 4: one transaction with data going out. The input is an OP1DriverSend and the data. Over 4 KiB it arrives as
// a memory descriptor, which is mapped here, and the output is as for selector 1.
static kern_return_t transactWithData(OP1Driver * driver, IOUserClientMethodArguments * arguments)
{
    if (arguments->structureOutputDescriptor == nullptr) return kIOReturnBadArgument;
    IOMemoryMap * inputMap = nullptr;
    const uint8_t * input = nullptr;
    uint64_t inputLength = 0;
    kern_return_t ret = kIOReturnSuccess;
    if (arguments->structureInput != nullptr) {
        input = (const uint8_t *)arguments->structureInput->getBytesNoCopy();
        inputLength = arguments->structureInput->getLength();
    } else if (arguments->structureInputDescriptor != nullptr) {
        ret = arguments->structureInputDescriptor->CreateMapping(0, 0, 0, 0, 0, &inputMap);
        if (ret != kIOReturnSuccess || inputMap == nullptr) {
            Log("mapping the input failed: 0x%x", ret);
            return ret != kIOReturnSuccess ? ret : kIOReturnNoMemory;
        }
        input = (const uint8_t *)inputMap->GetAddress();
        inputLength = inputMap->GetLength();
    } else {
        return kIOReturnBadArgument;
    }
    OP1DriverSend send = {};
    if (inputLength < OP1_DRIVER_SEND_DATA_OFFSET) {
        OSSafeReleaseNULL(inputMap);
        return kIOReturnBadArgument;
    }
    memcpy(&send, input, sizeof(send));
    if (send.commandLength < 12 || send.commandLength > sizeof(send.command)
        || OP1_DRIVER_SEND_DATA_OFFSET + (uint64_t)send.dataLength > inputLength) {
        OSSafeReleaseNULL(inputMap);
        return kIOReturnBadArgument;
    }
    IOMemoryMap * outputMap = nullptr;
    ret = arguments->structureOutputDescriptor->CreateMapping(0, 0, 0, 0, 0, &outputMap);
    if (ret != kIOReturnSuccess || outputMap == nullptr) {
        Log("mapping the output failed: 0x%x", ret);
        OSSafeReleaseNULL(inputMap);
        return ret != kIOReturnSuccess ? ret : kIOReturnNoMemory;
    }
    driver->Transact(send.command, send.commandLength, true, input + OP1_DRIVER_SEND_DATA_OFFSET, send.dataLength,
                     (uint8_t *)outputMap->GetAddress(), outputMap->GetLength());
    outputMap->release();
    OSSafeReleaseNULL(inputMap);
    return kIOReturnSuccess;
}

bool OP1UserClient::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(OP1UserClient_IVars, 1);
    return ivars != nullptr;
}

kern_return_t IMPL(OP1UserClient, Start)
{
    kern_return_t ret = Start(provider, SUPERDISPATCH);
    if (ret != kIOReturnSuccess) return ret;
    ivars->driver = OSDynamicCast(OP1Driver, provider);
    if (ivars->driver == nullptr) return kIOReturnError;
    ivars->driver->retain();
    Log("opened");
    return kIOReturnSuccess;
}

kern_return_t IMPL(OP1UserClient, Stop)
{
    Log("closed");
    OSSafeReleaseNULL(ivars->driver);
    return Stop(provider, SUPERDISPATCH);
}

void OP1UserClient::free()
{
    IOSafeDeleteNULL(ivars, OP1UserClient_IVars, 1);
    super::free();
}

kern_return_t OP1UserClient::ExternalMethod(uint64_t selector, IOUserClientMethodArguments * arguments,
                                            const IOUserClientMethodDispatch * dispatch, OSObject * target,
                                            void * reference)
{
    if (selector == 1) return transact(ivars->driver, arguments);
    if (selector == 4) return transactWithData(ivars->driver, arguments);
    if (selector == 2) {
        if (arguments->structureInput == nullptr || arguments->structureInput->getLength() < 8) return kIOReturnBadArgument;
        uint32_t input[2] = {};
        memcpy(input, arguments->structureInput->getBytesNoCopy(), 8);
        OP1DriverRecovery recovery = {};
        ivars->driver->Recover(input[0], input[1], &recovery);
        arguments->structureOutput = OSData::withBytes(&recovery, sizeof(recovery));
        return arguments->structureOutput != nullptr ? kIOReturnSuccess : kIOReturnNoMemory;
    }
    if (selector == 3) {
        if (arguments->structureInput == nullptr || arguments->structureInput->getLength() < 4) return kIOReturnBadArgument;
        uint32_t size = 0;
        memcpy(&size, arguments->structureInput->getBytesNoCopy(), 4);
        return ivars->driver->SetFirstReadSize(size) ? kIOReturnSuccess : kIOReturnBadArgument;
    }
    if (selector != 0) return kIOReturnBadArgument;
    if (arguments->structureOutputMaximumSize < sizeof(OP1DriverStatus)) return kIOReturnNoSpace;
    OP1DriverStatus status = {};
    ivars->driver->CopyStatus(&status);
    arguments->structureOutput = OSData::withBytes(&status, sizeof(status));
    return arguments->structureOutput != nullptr ? kIOReturnSuccess : kIOReturnNoMemory;
}
