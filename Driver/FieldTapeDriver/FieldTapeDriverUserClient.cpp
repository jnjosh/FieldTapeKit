#include <os/log.h>
#include <string.h>

#include <DriverKit/DriverKit.h>
#include <DriverKit/OSData.h>

#include "FieldTapeDriver.h"
#include "FieldTapeDriverUserClient.h"
#include "FieldTapeDriverInterface.h"

#define Log(fmt, ...) os_log(OS_LOG_DEFAULT, "FieldTapeDriver: user client: " fmt, ##__VA_ARGS__)

struct FieldTapeDriverUserClient_IVars {
    FieldTapeDriver * driver;
};

// Selector 1. The input arrives as bytes up to 4 KiB and as memory to map beyond that. The output is always larger
// than 4 KiB, so it's memory to map.
static kern_return_t transact(FieldTapeDriver * driver, IOUserClientMethodArguments * arguments)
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
    IOMemoryMap * outputMap = nullptr;
    ret = arguments->structureOutputDescriptor->CreateMapping(0, 0, 0, 0, 0, &outputMap);
    if (ret != kIOReturnSuccess || outputMap == nullptr) {
        Log("mapping the output failed: 0x%x", ret);
        OSSafeReleaseNULL(inputMap);
        return ret != kIOReturnSuccess ? ret : kIOReturnNoMemory;
    }
    ret = driver->Transact(input, inputLength, (uint8_t *)outputMap->GetAddress(), outputMap->GetLength());
    outputMap->release();
    OSSafeReleaseNULL(inputMap);
    // A failed USB transfer is in the reply's ioError, so the call succeeds once the reply is written. Only a request
    // the driver couldn't read fails the call.
    return ret == kIOReturnBadArgument ? ret : kIOReturnSuccess;
}

bool FieldTapeDriverUserClient::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(FieldTapeDriverUserClient_IVars, 1);
    return ivars != nullptr;
}

kern_return_t IMPL(FieldTapeDriverUserClient, Start)
{
    kern_return_t ret = Start(provider, SUPERDISPATCH);
    if (ret != kIOReturnSuccess) return ret;
    ivars->driver = OSDynamicCast(FieldTapeDriver, provider);
    if (ivars->driver == nullptr) return kIOReturnError;
    ivars->driver->retain();
    return kIOReturnSuccess;
}

kern_return_t IMPL(FieldTapeDriverUserClient, Stop)
{
    OSSafeReleaseNULL(ivars->driver);
    return Stop(provider, SUPERDISPATCH);
}

void FieldTapeDriverUserClient::free()
{
    IOSafeDeleteNULL(ivars, FieldTapeDriverUserClient_IVars, 1);
    super::free();
}

kern_return_t FieldTapeDriverUserClient::ExternalMethod(uint64_t selector, IOUserClientMethodArguments * arguments,
                                                        const IOUserClientMethodDispatch * dispatch, OSObject * target,
                                                        void * reference)
{
    switch (selector) {
    case FieldTapeDriverSelectorInfo: {
        if (arguments->structureOutputMaximumSize < sizeof(FieldTapeDriverInfo)) return kIOReturnNoSpace;
        FieldTapeDriverInfo info = {};
        ivars->driver->CopyInfo(&info);
        arguments->structureOutput = OSData::withBytes(&info, sizeof(info));
        return arguments->structureOutput != nullptr ? kIOReturnSuccess : kIOReturnNoMemory;
    }
    case FieldTapeDriverSelectorTransact:
        return transact(ivars->driver, arguments);
    default:
        return kIOReturnBadArgument;
    }
}
