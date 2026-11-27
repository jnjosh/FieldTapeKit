# Adding the Driver to Your App

Embed FieldTapeDriver, the USB driver FieldTapeKit uses to reach the OP-1 on an iPad.

## Overview

On iOS and iPadOS, ``FieldDevice/connections`` finds the OP-1 only through FieldTapeDriver, a USBDriverKit driver whose source is in the repository's `Driver/FieldTapeDriver/`. Reading through ImageCaptureCore stalled about one large read in three. Through the driver, which reads the way libmtp does, none of 400 whole reads of a 22 MB track stalled on an iPad Pro, and its tape copies and restores matched byte for byte.

Swift Package Manager can't build a DriverKit extension, so your app's Xcode project builds the driver from its source, and your app embeds it. On macOS, FieldTapeKit uses ImageCaptureCore, and the driver isn't needed.

> Important: The driver runs only on iPads with an M-series chip. An iPhone, or an iPad without one, can't load drivers, so ``FieldDevice/connections`` finds no OP-1 there, and nothing says why. To reach the OP-1 there, choose ImageCaptureCore, as <doc:ChoosingARoute> shows.

### Add the driver's target

Add a DriverKit extension target to your app's project, with the sources in `Driver/FieldTapeDriver/`: the two `.iig` files and the two `.cpp` files. Then set it up like this:

- **Base SDK and supported platforms:** DriverKit, with a deployment target of DriverKit 27.0.
- **Bundle identifier:** under your app's, such as `com.example.TapeApp.Driver`.
- **Info.plist:** `Driver/FieldTapeDriver/Info.plist`. Its personality matches the OP-1's USB device, vendor 9063 (0x2367) and product 258 (0x0102). Its user client class is `FieldTapeDriverUserClient`.
- **Header search path:** FieldTapeKit's `Sources/FieldTapeDriverInterface/include`, which holds the interface the driver shares with FieldTapeKit. For a package dependency, that's inside the checkout Xcode keeps in your project's derived data, under `SourcePackages/checkouts/FieldTapeKit/`.
- **Other linker flags:** `-framework DriverKit -framework USBDriverKit`.
- **C++ language dialect:** C++17.

Then add the driver to your app's target as a dependency, embedded, for iOS only if your app also runs on macOS. Xcode puts it in the app's `SystemExtensions` folder.

FieldCheck, the app that checks FieldTapeKit on real OP-1s, does all of this in its XcodeGen spec, `FieldCheck/project.yml`. Copy from it.

### Add the entitlements

The driver needs these two, in `Driver/FieldTapeDriver/FieldTapeDriver.entitlements`:

- `com.apple.developer.driverkit`
- `com.apple.developer.driverkit.transport.usb`, with the vendor ID 9063

Your app needs one, to open the driver's connection:

- `com.apple.developer.driverkit.communicates-with-drivers`

Development builds need only a paid Apple Developer Program team, with automatic signing: a personal team can't sign a driver. TestFlight and App Store builds need Apple to grant the USB entitlement for the OP-1's vendor ID, which belongs to Teenage Engineering, so a request may be refused or questioned.

### Give the person a way to turn it on

Every driver starts turned off. The person turns it on in Settings › Apps › your app › Drivers. That page appears only when your app has settings of its own, so an app with none needs a Settings bundle. A single group with a footer saying what to do is enough.

Tell the person in your app when no OP-1 appears: turn on the driver, then plug in the OP-1 and enter MTP mode. FieldTapeKit can't tell your app whether the driver is installed, turned off or missing.

> Tip: Only one app's driver should be on at a time. Each one matches the OP-1, and which one the system picks isn't known.

### Connect

Nothing else changes. Iterate ``FieldDevice/connections`` as on any platform. When the person turns the driver on and plugs in the OP-1, it appears as a ``FieldDevice/ConnectionEvent/connected(_:)`` event. When the OP-1 is unplugged, or leaves MTP mode, it's a ``FieldDevice/ConnectionEvent/disconnected(_:)`` event.

If a transfer stalls, the driver gives up once 5 seconds pass with no data, and the connection ends with ``FieldError/Code/disconnected``. The OP-1 then needs to leave MTP mode and enter it again, as after a stall through ImageCaptureCore. <doc:HandlingErrors> covers what a call reports.

The iOS simulator has no USB devices, so there ``FieldDevice/connections`` yields one simulated OP-1 with no tapes instead. For other contents, use ``FieldDevice/simulated(_:)``, as <doc:TestingWithTheSimulatedOP1> shows.

## See Also

- <doc:IntegratingWithYourApp>
- <doc:Performance>
- <doc:HandlingErrors>
