# Plan: interchangeable MTP routes behind a fixed public API

**Status:** Accepted by the owner on 2026-11-27. Steps 1 to 3 were built on 2026-11-27, and step 4 passed on the iPad the same day. Step 5 passed on the Mac the same day. Step 6 passed on the iPad the same day, through both routes, and step 7 was written the same day. **Every step is done.**
**Date:** 2026-11-27

The owner wants the ways of reaching the OP-1 to be interchangeable: FieldTapeDriver, ImageCaptureCore, and the simulated OP-1. Then both real routes can be tested side by side, and the iPhone can come back through ImageCaptureCore if that's decided (`docs/FUTURE.md`). The other aim is to keep the public API from changing in ways nobody planned while that work goes on. This plan does both in steps. Each step is committable, and each hardware run is one the owner starts.

## What's known

- **Sending a transaction is already abstracted.** `MTPTransport` (`Sources/FieldTapeKit/Session/MTPTransport.swift`) is one internal method, `transact(command:dataOut:)`. It has three conformers: `ImageCaptureTransport`, `DriverTransport` and `SimulatedMTPDevice`. `MTPSession`, and everything public on `FieldDevice` above it, don't know which one they're on.
- **Finding devices isn't abstracted.** `DeviceMonitor` picks a route with `#if`:
  - In the iOS simulator, nothing.
  - On iOS and iPadOS, `DriverMonitor`.
  - On macOS, its own ImageCaptureCore code, which sits in the same class.
  - Both real routes repeat the same work: open, call `FieldDevice.connect(over:)`, handle a removal during opening, mark the transport and the device gone, and tell `ConnectionHub`.
- **The session looks at concrete types.** `FieldDevice.connect` uses `is` and `as?` on the transport to fill in `TransportKind` and `DriverConnectionInfo`.
- **The read pattern is tied to a transport.** `sendsObjectPropertyRequests`, libmtp's two property requests before each GetObject, is a property of the transport, and only `DriverTransport` turns it on. The other half of libmtp's pattern, reading 512 bytes and then 16 KiB, is in the driver itself, and ImageCaptureCore doesn't let an app choose it.
- **The simulated OP-1 doesn't go through `connections`.** In the iOS simulator, FieldCheck's `-SimulatedOP1` adds a `FieldDevice.simulated` by hand (`FieldCheck/FieldCheck/FieldCheckApp.swift`). So a reconnect, or an OP-1 that can't be opened, can't be tested without hardware.
- **The public signatures have barely moved.** The driver work changed behavior and documentation: what's found on iOS, and a stall becoming `disconnected`. beta.2's four API breaks were all `package` enum cases. The public `ConnectionEvent.couldNotOpen` is documented in ImageCaptureCore's terms.
- **API changes are only checked when releasing.** RELEASING.md runs `swift package diagnose-api-breaking-changes` against the previous tag. That finds breaks, not additions, and only at release time.

## Decisions

1. **No public API change.** `FieldDevice.connections` stays as it is, and each platform's default route stays as today:
   - FieldTapeDriver on iOS and iPadOS.
   - ImageCaptureCore on macOS.
   - The simulated route in the iOS simulator. There, `connections` yields nothing today, so this changes what it yields, and the CHANGELOG says so.

   Everything new is `package` or internal.
2. **A route finds OP-1s and gives a transport for each one. `DeviceMonitor` does the rest.** The protocol is roughly:

   ```swift
   @MainActor protocol MTPRoute: AnyObject {
       func start(_ report: @escaping @MainActor (RouteEvent) -> Void)
       func stop()
   }

   enum RouteEvent {
       case found(RouteKey, any MTPTransport, USBIdentity?)  // ready for PTP
       case removed(RouteKey)
       case note(RouteKey, String)                           // what ImageCaptureCore reports by itself
       case couldNotOpen(FieldError)
       case failed(FieldError)                               // such as .notAuthorized: ends every stream
   }
   ```

   - **What a route does:** whatever its platform needs before PTP can be sent. ImageCaptureCore asks for authorization, opens its session and waits for the catalog. The driver opens its service and sends OpenSession.
   - **What `DeviceMonitor` does:** calls `FieldDevice.connect(over:)` for every route alike, handles a removal during the connect, marks things gone, passes notes to the session, and feeds `ConnectionHub`.
   - **The name:** "route" rather than "engine", since the session above it is the engine and this is only the way to the device. The owner may prefer another name.
3. **The route is injected.** `DeviceMonitor` takes one route when it's made.
   - `FieldDevice.connections` uses a shared monitor with the platform's default.
   - A `package` entry point, `FieldDevice.connections(through:)`, makes its own monitor and hub, for FieldCheck and tests. There's no global setting to change, so tests can run in parallel, each with its own route.
4. **One route at a time per monitor.** On the iPad the driver claims the OP-1's interface, so ImageCaptureCore wouldn't see it. Two routes on one monitor would report one OP-1 twice.
5. **Transports describe themselves.** Each one reports its kind, its USB identity, and any details of its own, such as what the driver claimed and how OpenSession answered. `FieldDevice.connect` no longer checks types.
6. **The read pattern is a session setting, not a transport property.** Each route gives a default: the property requests on for the driver, off for ImageCaptureCore and the simulator. FieldCheck can change it, so ImageCaptureCore can be tried with the property requests too. The 512-byte and 16 KiB USB reads stay in the driver.
7. **The simulated route is `package` for now.** It plugs in, unplugs and reconnects simulated OP-1s, opens them slowly, or fails to open them, as a test asks. A public version for apps' previews and tests would add to the public API, so it goes in `docs/FUTURE.md` as a candidate.
8. **The public API is checked on every change, not only at release.** A checked-in copy of the public interface, and a script that fails when the build's interface differs from it. Changing the public API then means updating that file in the same commit, where it shows in review.
9. **No new ADR.** The public API stays fixed, and ADR 0001 and ADR 0004 already decided the transports. Their change logs get a note when the routes land. Making the route choice public would need an ADR of its own.

## Steps

1. **The public API guard (decision 8).**
   - `scripts/check-api.sh` builds FieldTapeKit with library evolution, writes its public `.swiftinterface`, and compares it with `api/FieldTapeKit.swiftinterface`. It filters out compiler-version lines and anything else that changes between builds. `--update` rewrites the file.
   - First, check that the interface comes out the same on two clean builds. If it doesn't, use the API digester's `-dump-sdk` JSON instead, filtered to public declarations.
   - RELEASING.md and CLAUDE.md say to run it, and CLAUDE.md says a change to `api/` needs the owner's yes.
   - **Check:** it passes on `main`, and a public declaration added in a scratch edit makes it fail.
   - **Built on 2026-11-27.**
     - The interface came out the same on two clean builds. The macOS and iOS interfaces differ only in the compiler's `// swift-module-flags` line, so one copy checks both, and the script fails if the two ever differ.
     - The script leaves out the `// swift-` header lines. The imports stay in, since a public import is part of what an app sees.
     - **The copy, `api/FieldTapeKit.swiftinterface`,** is 619 lines, and matches `1.0.0-beta.2`, since only documentation has changed since the tag.
     - **The checks:**
       - A public property added in a scratch edit failed, with the diff.
       - The same property as `package` passed.
       - A full check takes about 20 s.
2. **Transports describe themselves, and the read pattern moves to the session (decisions 5 and 6).**
   - `MTPTransport` gains a description: its kind, its USB identity, and the driver's details where there are any. `TransportKind` and `DriverConnectionInfo` are filled in from it.
   - `sendsObjectPropertyRequests` moves from the transport to a session setting, with each transport's default for now.
   - **Check:** the package's tests pass on the Mac and the iOS simulator, and `scripts/check-api.sh` shows no change.
   - **Built on 2026-11-27.**
     - **`MTPTransport.details`** is a `TransportDetails`, with its kind, its USB identity, FieldTapeDriver's details where there are any, and its default `ReadPattern`. A transport that doesn't say, such as a test's, is `.other`, with no USB identity.
       - `ImageCaptureTransport` takes its USB identity when it's made.
       - `DriverTransport` builds its details from what the driver claimed and how OpenSession answered.
       - The simulated OP-1 reports `.simulated`, with the OP-1's USB identity.
     - **`FieldDevice.connect(over:)`** has no `usb:` and no type checks. `FieldDevice` fills `transport`, `usb` and `driverConnection` from the details.
     - **`ReadPattern`** has two cases, `.getObjectOnly` and `.propertyRequestsFirst`. It's the session's: `MTPSession(transport:readPattern:)` and `FieldDevice.connect(over:readPattern:)` take one, and the transport's default is used without one. The driver's default is `.propertyRequestsFirst`, and every other transport's is `.getObjectOnly`, as before. `sendsObjectPropertyRequests` is gone.
     - **One behavior change, in tests only:** connecting over a `SimulatedMTPDevice` now reports the OP-1's USB identity, as `FieldDevice.simulated(_:)` already did, not none.
     - **The checks:**
       - 383 tests pass on the Mac and 382 on the iOS simulator. Three tests are new, and the driver's property-flag test became part of one.
       - The API check shows no change.
       - FieldCheck wasn't rebuilt, since nothing it uses changed.
       - Not run on hardware.
3. **The route protocol, `DeviceMonitor` as the one place that connects, and the simulated route (decisions 2, 3, 4 and 7).**
   - `MTPRoute`, `RouteEvent`, and `DeviceMonitor(route:)` built on `ConnectionHub`.
   - `SimulatedRoute`, with `plugIn`, `unplug`, a delay before `found`, and a failure to open.
   - `FieldDevice.connections(through:)`, `package`.
   - The two real routes stay as they are in this step, adapted to `MTPRoute`, so behavior doesn't change yet.
   - **Tests:** against the simulated route:
     - A listener hears every OP-1 already connected.
     - A reconnect makes a new `FieldDevice` with new handles.
     - An unplug during connecting reports nothing.
     - `couldNotOpen` and `failed` reach every listener.
     - Watching starts with the first listener and stops with the last.
   - **Check:** tests pass on both, and the API check shows no change.
   - **Built on 2026-11-27.** It's checked with the simulated route only.
     - **`MTPRoute`, `RouteKey` and `RouteEvent`** are in `Sources/FieldTapeKit/Device/MTPRoute.swift`, as decision 2 sketched. A route also owns its transports: it marks one removed before it reports `removed`, so nothing more goes through it.
     - **`DeviceMonitor(route:readPattern:timeout:slowAfter:)`** is now the generic monitor. It's the one place that calls `FieldDevice.connect(over:)`, and it keeps each OP-1's notes until it's connected. An OP-1 that goes while it's being connected is dropped quietly, not reported as `couldNotOpen`.
     - **`SimulatedRoute`** plugs in, unplugs and reconnects `SimulatedMTPDevice`s, with a delay before they're ready if a test asks. It can also fail to open one, fail the route, and send notes. Each plug-in gets a new `SimulatedConnection`, so a `FieldDevice` from before an unplug stays disconnected. Plugging one in again first runs `leaveAndReenterMTPMode()`, as a real reconnect does.
     - **Three things differ from the plan:**
       - **The real routes aren't adapted yet,** so that steps 4 and 5 don't redo them. The ImageCaptureCore code is unchanged, but its class is renamed from `DeviceMonitor` to `ImageCaptureMonitor`, in `ImageCaptureMonitor.swift`. It still backs `FieldDevice.connections`, with `DriverMonitor` on iOS. Behavior is unchanged.
       - **`FieldDevice.connections(through:)` is internal, not `package`.** `SimulatedMTPDevice` is internal, so a package `SimulatedRoute` can't take one. Step 6 adds what FieldCheck needs to choose a route.
       - **The iOS simulator's default route** stays as it is until step 6, which makes the simulated route its default along with FieldCheck's `-Route simulated`.
     - **The checks:**
       - 12 new tests in `RouteTests` pass, three runs in a row.
       - 395 tests pass on the Mac and 394 on the iOS simulator.
       - The API check shows no change, and the documentation builds.
4. **`DriverRoute` (decision 2).**
   - `DriverMonitor` becomes `DriverRoute`. It watches IOKit, opens the user client, sends OpenSession, and reports `found` and `removed`. Its connect and its bookkeeping move to `DeviceMonitor`.
   - **Tests:** the existing `FakeDriver` tests, plus a fake `DriverWatch` that adds and removes a service.
   - **On the iPad, the owner runs FieldCheck level 1** against the 1.7.3 baseline. Plug the OP-1 into the iPad, enter MTP mode, then run it. It must pass as before.
   - **Built on 2026-11-27,** and not run on hardware yet.
     - **`DriverMonitor` is now `DriverRoute`,** in `DriverRoute.swift`. It watches IOKit, opens the driver, checks its interface version and sends OpenSession. Then it reports `found`, and `removed` once the service goes, after marking the transport removed. Its connecting and bookkeeping moved to `DeviceMonitor`.
     - **It takes its watch and its driver connection as two functions,** IOKit's by default, so tests can pass fakes. `DriverWatching` is the watch's one method, `stop()`.
     - **On iOS and iPadOS, `FieldDevice.connections` now goes through `DeviceMonitor(route: DriverRoute())`.** `ImageCaptureMonitor` no longer holds the driver, and is used only on macOS and in the iOS simulator, as before.
     - **What's the same:** the log messages, OpenSession as transaction 0, an already-open session being used, and each failure's `couldNotOpen` with the same code and underlying error.
     - **The checks:**
       - 9 new tests in `DriverRouteTests` pass, three runs in a row. They cover a service appearing, going and appearing twice, a driver that can't be opened, another interface version, a refused session, a watch that can't start, and watching stopping with the last listener.
       - 404 tests pass on the Mac and 403 on the iOS simulator.
       - The API check shows no change, the documentation builds, and FieldCheck builds for iOS.
   - **Passed on the iPad on 2026-11-27** (`firmware/1.7.3/runs/fieldcheck-2026-11-27T160132Z.txt` and the level 1 report from 16:02:04Z):
     - FieldCheck connected through FieldTapeDriver, and level 1 passed 21 of 21 against the 1.7.3 baseline, with nothing changed.
     - Its 10 whole reads of track 4 had no stall, at 1.2 to 1.3 s each, as before the change.
     - Unplugging the OP-1 was reported as `Disconnected`. Plugging it in again and entering MTP mode connected it again, and the second unplug was reported too, so `found` and `removed` work through the new route on hardware.
5. **`ImageCaptureRoute` (decision 2).**
   - The ImageCaptureCore half of `DeviceMonitor` becomes `ImageCaptureRoute`: browsing, authorization, the session, the catalog fallback, and its delegate notes as `note` events.
   - On iOS it's built, but it's the default only on macOS.
   - **On the Mac, the owner runs FieldCheck level 1.** Plug the OP-1 into the Mac, enter MTP mode, and quit FieldKit first. It must find the OP-1 and pass as it did before the split. Level 1 hasn't run on the Mac since beta.1, so a difference that isn't the split's may show.
   - **Built on 2026-11-27,** and not run on hardware yet.
     - **`ImageCaptureMonitor` is now `ImageCaptureRoute`,** in `ImageCaptureRoute.swift`. It browses, opens ImageCaptureCore's session, waits for the catalog or its 10 s fallback, and then reports `found`.
     - **Notes:** what ImageCaptureCore reports before `found` is kept by the route and reported just after it, in order. Later notes go straight to `DeviceMonitor`.
     - **On removal,** it marks the transport removed and reports `removed`. Connecting, the device bookkeeping and the hub moved to `DeviceMonitor`.
     - **`DeviceMonitor.shared`** now holds the platform's route: `DriverRoute` on iOS and iPadOS, and `ImageCaptureRoute` on macOS and in the iOS simulator, where it finds nothing, as before.
     - **On iOS, the route asks for authorization when it starts,** then browses, and a denial is `failed` with `.notAuthorized`. Nothing on iOS starts it yet. Step 6 lets FieldCheck choose it.
     - **No unit tests:** ImageCaptureCore's devices can't be faked. What it reports goes through `DeviceMonitor`, which `RouteTests` covers with the simulated route.
     - **The checks:**
       - 404 tests pass on the Mac and 403 on the iOS simulator.
       - The API check shows no change.
       - The documentation builds.
       - FieldCheck builds for iOS and for macOS.
   - **Passed on the Mac on 2026-11-27** (`firmware/1.7.3/runs/fieldcheck-2026-11-27T160832Z.txt` and the level 1 report from 16:08:41Z), its first level 1 run on the Mac since beta.1:
     - FieldCheck connected through ImageCaptureCore 0.65 s after launch.
     - ImageCaptureCore's "catalog ready" note, from before `found`, was logged ahead of the connection, so notes from before `found` reach the session in order.
     - Level 1 passed 18 against the 1.7.3 baseline, with nothing changed. The 3 checks that run only through FieldTapeDriver were not run, as expected.
     - The whole 22 MB read in `read.cost` took 1.18 s, with no stall.
     - Unplugging was reported as `Disconnected`, and plugging in again and entering MTP mode connected again.
6. **Choosing a route in FieldCheck.**
   - FieldCheck takes `-Route driver`, `-Route imageCaptureCore` or `-Route simulated` at launch, and `-PropertyRequests YES|NO`. It logs both choices.
   - On iOS, ImageCaptureCore asks for camera access only when it's chosen. `NSCameraUsageDescription` stays in FieldCheck's iOS Info.plist for that.
   - `-SimulatedOP1` becomes `-Route simulated`, through `connections` like real hardware.
   - **Apps don't change on iOS:** without the driver, they still find nothing.
   - **On the iPad, the owner runs level 1 twice:**
     1. With `-Route imageCaptureCore`. Turn the driver off in Settings, or ImageCaptureCore won't see the OP-1. Plug the OP-1 in and enter MTP mode, then run it.
     2. With `-Route driver`. Turn the driver back on, leave and re-enter MTP mode on the OP-1, then run it.

     An iPhone run of level 1 through ImageCaptureCore is optional.
   - **Built on 2026-11-27,** and not run on hardware yet.
     - **In FieldTapeKit:**
       - `FieldDevice.Route` is a `package` enum: `.fieldTapeDriver`, `.imageCaptureCore`, `.simulated(SimulatedContents)` and `.platform`.
       - `FieldDevice.connections(through:readPattern:)` takes one, and makes its own route and monitor.
       - `DeviceMonitor.shared` uses `.platform`, so the iOS simulator's `connections` now yields a simulated OP-1 with no tapes (decision 1). The CHANGELOG's Unreleased section and four places in the DocC catalog say so.
     - **In FieldCheckKit:** `ConnectionChoice` reads `-Route` and `-PropertyRequests` from the launch arguments, names the choice for the log, and gives its connections. It's in FieldCheckKit because FieldCheck, outside the package, can't see `package` declarations. 4 tests cover it, including a simulated route that connects its OP-1.
     - **In FieldCheck:** it logs the route it watches through and any `-PropertyRequests`, then watches through the choice. `-SimulatedOP1` is gone: `-Route simulated` gives the same short tape, through `connections` like real hardware.
     - **Not changed:** level 1's `read.property-requests` and `read.no-stall` still run only through FieldTapeDriver, even with `-PropertyRequests YES` through ImageCaptureCore. Running them there would be a change to ADR 0003's checks, so it's left for the owner to decide after the comparison runs.
     - **The checks:**
       - 404 tests pass on the Mac and 403 on the iOS simulator in FieldTapeKit, and 142 in FieldCheckKit.
       - The API check shows no change, and the documentation builds.
       - FieldCheck builds for iOS and macOS.
   - **Passed on the iPad on 2026-11-27,** through both routes (`firmware/1.7.3/runs/`, from 16:16:22Z):
     - **First launch, 16:16:22Z:** FieldCheck watched through FieldTapeDriver and found nothing. That log is kept, but it's not a result.
     - **Through ImageCaptureCore, 16:17:34Z,** with `-Route imageCaptureCore` and the driver turned off in Settings:
       - FieldCheck found the OP-1 29.6 s after launch, with the camera prompt in between.
       - Level 1 passed 18, with nothing changed, and the driver's 3 checks not run.
       - `read.cost`'s whole read of the 22 MB track took 1.18 s, with no stall.
       - Unplugging was reported.
       - **This answers the plan's risk:** ImageCaptureCore sees the OP-1 on an iPad with FieldTapeDriver installed but turned off. So both routes can be compared on one iPad.
     - **Through FieldTapeDriver, 16:19:12Z,** with the driver turned on again: level 1 passed 21 of 21, its 10 whole reads had no stall, and unplugging was reported.
     - **Not tried:** `-PropertyRequests`, and the iPhone.
7. **Documentation.**
   - ADR 0001's and ADR 0004's change logs.
   - The CHANGELOG: the iOS simulator's `connections` now yields the simulated OP-1, and nothing else public changes.
   - `couldNotOpen`'s documentation, written for any route.
   - STATUS.md.
   - FUTURE.md: a public simulated route, and the iPhone entry pointing to the new route choice.

   - **Written on 2026-11-27.**
     - ADR 0001 has a change log now, with its first entry, and ADR 0004's change log has one more.
     - `ConnectionEvent.couldNotOpen`'s documentation, *Handling Errors* and `ConnectionHub`'s comment are written for any route.
     - The CHANGELOG's Unreleased section has the iOS simulator's simulated OP-1, from step 6. Nothing else public changed.
     - FUTURE.md: the iPhone entry says ImageCaptureCore is now testable on iOS, and two new entries cover a public simulated route and level 1's driver checks through ImageCaptureCore.
     - STATUS.md.
     - The documentation builds, the API check shows no change, and the tests pass.

## Risks

- **Step 5 changes code that hasn't run on the Mac since beta.1.** A Mac run before step 5 gives something to compare against. If the owner wants that, it goes first.
- **The interface file may not be stable across builds.** If it isn't, step 1 falls back to the digester's dump, which is noisier to read.
- **ImageCaptureCore and the driver on one iPad.** Switching routes needs the driver turned off in Settings. **Answered on 2026-11-27:** with the driver installed and off, ImageCaptureCore saw the OP-1 and level 1 passed (step 6).
- **A route that's never the default can rot.** On iOS, ImageCaptureCore would only run when FieldCheck chooses it. The simulated route keeps `DeviceMonitor`'s rules tested, but not ImageCaptureCore itself.
- **Size:** steps 3 to 5 move about 400 lines between files. Each step keeps behavior the same, so a step can be reviewed by its tests and its hardware run.
