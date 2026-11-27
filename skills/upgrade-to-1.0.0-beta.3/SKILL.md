---
name: upgrade-fieldtapekit-1-0-0-beta-3
description: Upgrade an app that uses FieldTapeKit from 1.0.0-beta.2 to 1.0.0-beta.3, and reason about its routes to the OP-1, FieldTapeDriver and ImageCaptureCore. Use when the person asks to update FieldTapeKit to beta.3, asks how the app should reach the OP-1 on an iPhone or without the driver, or wants a fallback when the driver can't be turned on. Covers the dependency, the iOS simulator's new simulated OP-1, choosing a route, and what ImageCaptureCore on iOS needs.
---

# Upgrading FieldTapeKit from 1.0.0-beta.2 to 1.0.0-beta.3

FieldTapeKit reads and writes the files on a Teenage Engineering OP-1 Field over USB. beta.3 adds no breaking changes. It lets an app choose how FieldTapeKit reaches the OP-1, its route, and says which route each connection came through. Only one behavior changes: in the iOS simulator, `FieldDevice.connections` now yields a simulated OP-1.

If the app is on beta.1, follow `skills/upgrade-to-1.0.0-beta.2/` first. It embeds FieldTapeDriver, and this skill assumes that's done.

## Before you start

- **Find the current version** in `Package.resolved`. It should be `1.0.0-beta.2`.
- **Find what the app targets,** from its project or XcodeGen spec: iOS, iPadOS, macOS. Then find whether it has to support iPhones or iPads without an M-series chip. Ask the person if the project doesn't say.
- **Ask before adding an Info.plist key, a setting, or a new route to the app.** Those are product decisions.

## 1. Update the dependency

Pin the exact version, since `from:` doesn't pick pre-releases:

- **In a `Package.swift`:** `.package(url: "<FieldTapeKit's URL>", exact: "1.0.0-beta.3")`.
- **In an Xcode project:** set the rule to **Exact Version** `1.0.0-beta.3`.

Resolve packages and check that `Package.resolved` names `1.0.0-beta.3`. It should build with no source changes.

## 2. Check what the iOS simulator now finds

In the iOS simulator, `FieldDevice.connections` used to yield nothing. Now it yields one simulated OP-1: firmware 1.7.3, no tapes, both album sides empty. It connects as soon as watching starts, and never disconnects.

Look for code that relied on finding nothing in the simulator:
- UI tests or previews that expect a "plug in your OP-1" screen.
- `#if targetEnvironment(simulator)` branches that faked an OP-1 with `FieldDevice.simulated(_:)` alongside `connections`. Those now show two OP-1s.

Tell the person what you found, and change only what they agree to.

## 3. Understand the routes

A `FieldDevice.Route` is a way to reach OP-1s:

| Route | Where it works | What it needs | What to know |
| --- | --- | --- | --- |
| `.fieldTapeDriver` | iPads with an M-series chip | The driver embedded in the app (beta.2's skill), and turned on in Settings › Apps › the app › Drivers | Reads like libmtp. No stall seen in hundreds of whole reads of a 22 MB track. The default on iOS and iPadOS. |
| `.imageCaptureCore` | Any iPhone, iPad or Mac | `NSCameraUsageDescription` in the iOS app's Info.plist. On an iPad, the driver turned off in Settings, or it claims the OP-1 first | Large reads can stall, about one in three on an iPad. A stall ends as `.disconnected`, and the OP-1 then has to leave MTP mode and enter it again. The default on macOS. Not yet checked on an iPhone since beta.3. |
| `.platform` | Everywhere | | What `FieldDevice.connections` uses: the driver on iOS and iPadOS, ImageCaptureCore on macOS, a simulated OP-1 in the iOS simulator. |

Facts to reason from:
- **`FieldDevice.connections` is `FieldDevice.connections(through: .platform)`.** Every listener to one route shares one watch, so it's safe to iterate the same route from several places.
- **Only one route can hold an OP-1 at a time.**
- **FieldTapeKit can't tell whether the driver is installed, turned off, or unsupported.** On a device where it can't run, `.fieldTapeDriver` just finds nothing. The app has to decide, from the device or from a setting.
- **`Route` is a struct with static values, not an enum.** More routes may come, such as an automatic fallback. Compare with `==`, and never write an exhaustive `switch` over it.
- **A connected device says which route it came through,** in `device.route`. Its `description` is a name for logs: "FieldTapeDriver", "ImageCaptureCore", "the simulated OP-1".
- **The safety rules are the same on every route.** Verified copies, nothing deleted without one, and the first failure stops everything.

## 4. Decide whether the app needs another route

Ask the person which applies:

- **iPads with an M-series chip only:** keep `FieldDevice.connections`. Nothing to change. Optionally log `device.route` (step 6).
- **iPhones, or iPads without an M-series chip:** those can only use `.imageCaptureCore`. Go on to step 5, and make sure the person knows about the stall.
- **A fallback** for people who can't turn the driver on: offer ImageCaptureCore behind a setting, such as "Connect without the driver". Go on to step 5.

Don't switch routes automatically on a timeout or an empty list. An OP-1 not in MTP mode looks the same as a missing driver.

## 5. Add ImageCaptureCore on iOS, if the person chose it

1. **Info.plist:** add `NSCameraUsageDescription` to the iOS app, saying it's for talking to the OP-1 over USB and that the camera is never used. iOS treats an OP-1 in MTP mode as a camera. If the person declines, the stream ends with `FieldError.Code.notAuthorized`, so handle that with a message pointing to Settings › the app › Camera.
2. **Choose the route** where the app starts watching:

   ```swift
   func connections(withoutDriver: Bool) -> some AsyncSequence<FieldDevice.ConnectionEvent, any Error> {
       FieldDevice.connections(through: withoutDriver ? .imageCaptureCore : .platform)
   }
   ```

   When the choice changes, cancel the task iterating the old stream before starting the new one.
3. **Tell the person about the driver switch.** On an iPad with the driver turned on, ImageCaptureCore can't see the OP-1. The fallback setting's text should say to turn the driver off.
4. **Plan for stalls:**
   - After `.disconnected`, show the error's `localizedRecoverySuggestion`, which says to leave MTP mode on the OP-1 and enter it again.
   - Show `FieldError.changed`, so the person knows what changed.
   - Don't retry writes.

## 6. Optional: say which route a connection came through

Use `device.route` where the app shows or logs a connection. Warn about stalls only when it's `.imageCaptureCore`:

```swift
if device.route == .imageCaptureCore { /* a large copy can stall */ }
logger.info("Connected through \(device.route)")
```

## 7. Verify

- **Build** for every platform the app targets, and run its tests. Expect the iOS simulator to show the simulated OP-1 now.
- **Hardware, which only the person can do:**
  - On an M-series iPad with the driver on, the OP-1 appears through FieldTapeDriver, as before.
  - If ImageCaptureCore was added: turn the driver off, choose ImageCaptureCore, allow camera access, plug in the OP-1 and enter MTP mode. It should appear, and `device.route` should be `.imageCaptureCore`.
  - On an iPhone, the same. It hasn't been checked there yet, so report what happens.
- **Logs:** `log stream --predicate 'subsystem == "com.jnjosh.FieldTapeKit"'`. The category `connections` names each route as it connects.

Report what changed, file by file. List what still needs the person: the camera prompt, the driver setting, and the hardware runs.

## Sources

From FieldTapeKit's repository at `1.0.0-beta.3`:
- `CHANGELOG.md`'s 1.0.0-beta.3 section.
- The DocC article *Choosing a Route*, and `Snippets/ChoosingARoute.swift`.
- ADR 0002's change log entry of 2026-11-27.
- The public API's difference from beta.2: `git diff 1.0.0-beta.2 1.0.0-beta.3 -- api/FieldTapeKit.swiftinterface`. It adds only `FieldDevice.Route`, `FieldDevice.connections(through:)` and `FieldDevice.route`.
