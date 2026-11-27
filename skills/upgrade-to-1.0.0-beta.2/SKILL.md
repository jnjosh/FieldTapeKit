---
name: upgrade-fieldtapekit-1-0-0-beta-2
description: Upgrade an app that uses FieldTapeKit from 1.0.0-beta.1 to 1.0.0-beta.2. Use when the person asks to update or upgrade FieldTapeKit to beta.2, or when an app on beta.1 stops finding the OP-1 on an iPad after the update. Covers the dependency, embedding FieldTapeDriver on iOS and iPadOS, entitlements, the Settings switch, error handling and the one new API.
---

# Upgrading FieldTapeKit from 1.0.0-beta.1 to 1.0.0-beta.2

FieldTapeKit reads and writes the files on a Teenage Engineering OP-1 Field over USB. In beta.2, on iOS and iPadOS, it reaches the OP-1 only through its own USB driver, FieldTapeDriver, and no longer through ImageCaptureCore. So **an iOS app that only bumps the version finds no OP-1 at all** until it embeds the driver. macOS is unchanged.

The public API only grew: `ReelArchive.details(contentsOf:)` and `ReelArchive.Details`. No public declaration was removed or changed. The rest of the upgrade is project setup and behavior.

## Before you start

- **Find out what the app targets.** Read the app's Xcode project or XcodeGen spec and its `Package.swift`, if it has one.
  - **macOS only:** do step 1 and steps 6 to 8, and skip the driver.
  - **iOS or iPadOS:** do every step.
- **Find the current version** in `Package.resolved`. It should be `1.0.0-beta.1`. If it's older, stop: this skill covers beta.1 to beta.2 only.
- **Ask the person before changing signing, entitlements or bundle identifiers.** Those touch their Apple Developer account.
- **Know the hardware limits:**
  - The driver runs only on iPads with an M-series chip.
  - An iPhone, or an iPad without M-series, finds no OP-1 with beta.2, and nothing says why. If the app has to work on an iPhone, tell the person and stop. Staying on beta.1 is their call.
  - A driver signed for development needs a paid Apple Developer Program team. TestFlight and the App Store need Apple to grant the USB entitlement for the OP-1's vendor ID, which belongs to Teenage Engineering, and that may not be granted.

## 1. Update the dependency

Pre-releases aren't picked by `from:`, so pin the exact version:

- **In a `Package.swift`:** `.package(url: "<FieldTapeKit's URL>", exact: "1.0.0-beta.2")`.
- **In an Xcode project:** set the package's rule to **Exact Version** `1.0.0-beta.2`, or edit the requirement in the `.xcodeproj` or XcodeGen spec.
- **Then** resolve packages, and check that `Package.resolved` names `1.0.0-beta.2`.

It should build without source changes. If it doesn't, the cause isn't this upgrade's public API: look at what the error names.

## 2. Add the driver's target (iOS and iPadOS)

Swift Package Manager can't build a DriverKit extension, so the app's project builds FieldTapeDriver from its source. The full guide is the DocC article *Adding the Driver to Your App*, `Sources/FieldTapeKit/FieldTapeKit.docc/Articles/AddingTheDriver.md`, at the `1.0.0-beta.2` tag. FieldCheck's `FieldCheck/project.yml` at that tag does all of it and is the reference to copy from.

Add a DriverKit extension target with:

- **Sources:** the four files in FieldTapeKit's `Driver/FieldTapeDriver/`, the two `.iig` and the two `.cpp`.
- **Base SDK and supported platforms:** DriverKit, deployment target DriverKit 27.0.
- **Bundle identifier:** under the app's, such as `<app bundle ID>.Driver`.
- **Info.plist:** `Driver/FieldTapeDriver/Info.plist`, as it is. It matches the OP-1 in MTP mode, vendor 0x2367 and product 0x0102.
- **Header search path:** FieldTapeKit's `Sources/FieldTapeDriverInterface/include`.
  - For a local package, that's a path into it.
  - For a remote package, it's inside Xcode's checkout, `SourcePackages/checkouts/FieldTapeKit/` under the project's derived data. That hasn't been tried yet. If it can't be made to work, tell the person, and suggest a local copy of FieldTapeKit.
- **Other linker flags:** `-framework DriverKit -framework USBDriverKit`.
- **C++ language dialect:** C++17.

Then make the app target depend on the driver and embed it, for iOS only if the app also builds for macOS. Xcode puts it in the app's `SystemExtensions` folder.

The driver's files come from FieldTapeKit's source, so point the target at the package's copy rather than copying them into the app. That way the next upgrade brings the driver along.

## 3. Add the entitlements (iOS and iPadOS)

- **The driver:** use `Driver/FieldTapeDriver/FieldTapeDriver.entitlements`, which has `com.apple.developer.driverkit` and `com.apple.developer.driverkit.transport.usb` with vendor ID 9063.
- **The app:** add `com.apple.developer.driverkit.communicates-with-drivers` (true) to the app's iOS entitlements.

Use automatic signing with the person's paid team. A personal team can't sign a driver.

## 4. Give the person a way to turn the driver on (iOS and iPadOS)

Every driver starts off. The person turns it on in Settings › Apps › the app › Drivers, and that page appears only if the app has settings of its own.

- **If the app has no Settings bundle,** add one: a `Settings.bundle` with a `Root.plist` holding one group whose footer says to turn on the driver below, then plug in the OP-1 and enter MTP mode.
- **In the app's own UI,** where it waits for an OP-1, say the same thing. FieldTapeKit can't tell the app whether the driver is missing, turned off or unsupported.
- **Tell the person that only one app's driver should be on at a time.** Each one matches the OP-1, and which one the system picks isn't known. That includes FieldCheck's.

## 5. Remove what only ImageCaptureCore needed (iOS and iPadOS)

beta.1 on iOS asked for camera access, because ImageCaptureCore treats the OP-1 as a camera. beta.2 doesn't use ImageCaptureCore on iOS.

- **`NSCameraUsageDescription`:** if it's in the app's iOS Info.plist only for FieldTapeKit, it can go. Search the app for other camera use first, and ask if unsure. On macOS, keep it.
- **Code handling `FieldError.Code.notAuthorized` from `FieldDevice.connections`:** it stays valid, but nothing asks for that authorization on iOS now, so it won't happen there. Don't delete the handling. Text that tells the person to allow camera access is now wrong on iOS.

## 6. Check error handling against the new behavior

No signatures changed, but some outcomes did:

- **A stall now ends the connection at once.** A request that stalls, comes back empty after about 60 s through ImageCaptureCore, or gets no data for 5 s mid-transfer through the driver now throws `.disconnected`, and nothing more is sent on that `FieldDevice`.
  - In beta.1 the stalled request threw `.deviceRefused`.
  - Anything that retried on `.deviceRefused` to get past a stall should instead wait for a new `.connected` event.
  - The person has to leave MTP mode on the OP-1 and enter it again. `disconnected`'s recovery suggestion now says so, so showing `localizedRecoverySuggestion` is enough.
- **`FieldError.changed` can list a file whose state isn't known:** one whose write or delete was under way when the connection was lost. Code showing "what changed" should present those as "may have changed", not as done. A restore over an existing tape also no longer drops a new file its cleanup couldn't delete.
- **`FieldError.Code.timedOut` isn't thrown** (since before beta.1). Leave its handling, but don't rely on it.
- **A half-made tape or file is left in place after a stall,** and listed in `changed`. If the app offers cleanup, it has to happen after the reconnect.

Search the app for `.deviceRefused`, `.timedOut` and `.changed`, and for any retry loop around FieldTapeKit calls. Then check each one against the list above.

## 7. Optional: list archives quickly

`ReelArchive.details(contentsOf:)` returns a `ReelArchive.Details` with an archive's name, type, model, serial number, firmware, creation date, manifest and tracks. It reads `tape.json` and `reel.json` and skips the tracks, so it's about 30 ms for a full archive, against 0.24 s for `ReelArchive(contentsOf:)` on a Mac.

- **Where it fits:** an app that opens every archive with `ReelArchive(contentsOf:)` just to list them.
- **What it doesn't do:** check anything. A damaged archive lists as if it were fine.
- **Restores still need the full open,** and `Details` is a different type, so it can't reach a restore by mistake.

Suggest it, and change the app only if the person agrees.

## 8. Verify

- **Build** for every platform the app targets, including the driver for `generic/platform=DriverKit` if it's added on its own.
- **Run the app's tests.** Tests on `FieldDevice.simulated(_:)` behave as before, apart from the stall and `changed` behavior in step 6.
- **Hardware, which only the person can do:** on an M-series iPad, install the app, turn the driver on in Settings, plug in the OP-1 and enter MTP mode. The OP-1 should appear as a `.connected` event. Then unplug it, and it should be a `.disconnected` event. On a Mac, check that the OP-1 still appears as before, with FieldKit quit.
- **Logs:** FieldTapeKit now logs every MTP request under the subsystem `com.jnjosh.FieldTapeKit`, category `mtp`, and connections under the category `connections`. With no file names or contents, `log stream --predicate 'subsystem == "com.jnjosh.FieldTapeKit"'` shows whether the OP-1 was found and what it answered.

Report what was changed, file by file, and what still needs the person: signing, the Settings switch, and the hardware run.

## Sources

From FieldTapeKit's repository at `1.0.0-beta.2`:
- `CHANGELOG.md`'s 1.0.0-beta.2 section.
- The DocC articles *Adding the Driver to Your App* and *Handling Errors*.
- `FieldCheck/project.yml`, as a working setup.
- The public API's difference from beta.1: only `ReelArchive.Details` and `ReelArchive.details(contentsOf:)` were added.
