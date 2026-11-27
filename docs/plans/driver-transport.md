# Plan: the USB driver as FieldTapeKit's iPad transport

**Status:** Accepted by the owner on 2026-11-26, with decision 2 changed to the driver alone. Step 1 was built and passed on the iPad on 2026-11-26: 5 of 5 write cycles, and the OP-1 left MTP mode cleanly (PROBE-NOTES.md). Step 2 was built on 2026-11-26: the driver builds and signs in FieldCheck's project, and isn't run yet. Steps 3 and 4 were built on 2026-11-26 and are checked with a fake driver and the simulated OP-1 only. Step 5 was built and passed on the iPad on 2026-11-26: level 1 passed, and 100 of 100 whole-file reads through FieldTapeKit (PROBE-NOTES.md). Step 6 passed on the iPad the same day: both conformance suites and levels 2 and 3. Step 7 was built on 2026-11-26, and its three new checks passed on the OP-1 the same day, with a new level 1 baseline. **Every step is done.**
**Date:** 2026-11-26

ADR 0004's prototype, `research/OP1Driver/`, read the 22 MB track 300 times in 300 on the iPad with libmtp's whole pattern (mode 3), at 17.7 MB/s. The owner chose that pattern, and ADR 0002's safety rule 7 now lists its two property requests. ADR 0004's decision 2 is to add the driver as a second transport behind `MTPTransport`, on iPadOS only, with no change to the public API or the safety rules. This plan does that in steps. Each step is committable, and each hardware run is one the owner starts.

## What's known

- **The driver claims the OP-1 in MTP mode** on an M-series iPad, once the person turns it on in Settings › Apps › the app › Drivers. While it holds the OP-1, ImageCaptureCore doesn't see the OP-1, so FieldCheck didn't either.
- **Reads:** mode 3 has had no stall in 300 whole-file reads, and mode 2 has had 1 stall in 245. The 16 KiB mode stalled 3 times in 4.
- **Nothing recovers a stall** except leaving MTP mode and entering it again. Clearing the pipes, PTP Cancel and Device Reset are all accepted, and then the OP-1 answers nothing.
- **The prototype has only read.** ADR 0004's question 4 is still open: do SendObjectInfo, SendObject and DeleteObject work through the driver, and does the OP-1 leave MTP mode cleanly when the driver lets go?
- **The prototype's driver only reads.** It sends a command container, then reads the data and the response, 512 bytes first and 16 KiB after, 5 s a read. It has no data phase going out, and the app has to size the output buffer before each call.
- **The seam is small.** `MTPTransport` is one method, `transact(command:dataOut:)`, returning the data and the response container. `MTPSession` puts one request at a time through it and turns a timeout, or a slow empty answer, into `disconnected`. `DeviceMonitor` finds OP-1s with ImageCaptureCore and gives them to `ConnectionHub`, which `FieldDevice.connections` reads.
- **SwiftPM can't build a DriverKit extension.** The driver has to be a target in the app's Xcode project and be embedded in the app, and only then can FieldTapeKit's transport reach it.
- **Signing:** development builds need only the paid team. Distribution needs Apple's approval for Teenage Engineering's vendor ID, which may never come (ADR 0004).

## Decisions

1. **Where the driver lives:** `Driver/` at the repository root, renamed `FieldTapeDriver`. Each app adds it to its own Xcode project, as FieldCheck would through XcodeGen. Its interface header goes in a small C target in the package, shared by the driver and the Swift transport. A DocC article would explain how to embed it, plus the entitlements and the Settings switch.
   - Rejected: leaving it in `research/` and copying it into each app, or giving it a package of its own. The first gives two copies to keep in step. The second adds a package that SwiftPM still can't build.
2. **The driver is the only transport on iOS and iPadOS.** Decided by the owner on 2026-11-26, in place of running both: ImageCaptureCore isn't consistent, and keeping it working beside the driver would cost more.
   - `DeviceMonitor` watches only for the driver's service, through IOKit's matching notifications. It no longer asks for ImageCaptureCore's authorization on iOS.
   - **ImageCaptureCore's code stays,** `ImageCaptureTransport` and its tests included, but nothing on iOS or iPadOS uses it. The Mac keeps it as it is, since the driver is built for iPadOS only and the Mac isn't a target.
   - **The iPhone loses its transport,** since it can't load drivers. FieldTapeKit finds no OP-1 there until ImageCaptureCore is used again. The same goes for an iPad without an M-series chip, and for an iPad whose driver is turned off.
3. **The two property requests go only through the driver.** ADR 0002's amendment left open whether ImageCaptureCore sends them too. It doesn't. With decision 2, that only matters on the Mac.
4. **A stall fails fast.** If a read through the driver gets no data for 5 s mid-transfer, the transport throws `disconnected` straight away, rather than waiting for the session's 90 s. Nothing is sent after that, as safety rule 6 already says. The wait for the response after a SendObject may need to be longer, since the OP-1 writes to flash first, so step 1 measures it.
5. **No public API in this plan.** An app may later want to know that the driver is installed but turned off, so it can point the person to Settings. It's in `docs/FUTURE.md`.

Decisions 1, 2 and 4 are in ADR 0004's change log, since they shape how apps embed FieldTapeKit.

## Steps

1. **Prototype: writes and deletes (ADR 0004, question 4).** This step lives in `research/OP1Driver/`.
   - **Code:**
     - Add a data phase going out to the driver: a data container header, then the data in 16 KiB writes, with a zero-length packet when the length is a multiple of 512, as libmtp does.
     - Add a test that runs only while the OP-1 has fewer than 8 tapes. In a free tape slot it makes a new folder, sends a copy of `track_4.wav` into it, reads it back, matches it by SHA-256, deletes the file and the folder, and stops at the first failed check. It changes nothing that already exists. It logs how long the OP-1 takes to answer each SendObject.
   - **The owner runs it on the iPad,** then leaves MTP mode on the OP-1, to see that the OP-1 leaves cleanly while the driver holds it.
   - **If writes don't work through the driver, stop and decide again.** The driver and ImageCaptureCore can't share the OP-1, so a transport that only reads can't save a tape back.
2. **The driver, production form.**
   - Move it to `Driver/FieldTapeDriver/`, keeping the transaction call with data going in and out, and dropping recovery and the status polling.
   - Add the interface header to a C target, `FieldTapeDriverInterface`.
   - If the data is larger than the buffer, the driver reads the rest and drops it, then reports the size it needed, so the pipe is left clean.
   - **Check:** the driver builds on its own in FieldCheck's project, and the package's tests pass.
   - **Built on 2026-11-26.** `Driver/FieldTapeDriver/` has the driver, its user client, its Info.plist and its entitlements. `Sources/FieldTapeDriverInterface/` has the header, interface version 1.
     - **Two selectors:** 0 copies out what the driver claimed and its interface version, and 1 is one transaction, with or without data going out.
     - **It always reads as mode 3 does,** 512 bytes at the start of each container and 16 KiB after. The setting for that, and recovery, are gone.
     - **It sends nothing by itself,** not even the prototype's GetDeviceInfo, and it publishes its service only once its pipes are ready.
     - **Its waits:** 30 s for the OP-1 to start answering, as after data going out, and 5 s for each read once the answer is under way, which is decision 4's stall. After 16 zero-length packets in a row the answer counts as broken.
     - FieldCheck's project builds it as the target `FieldTapeDriver`, with the bundle ID `com.jnjosh.FieldCheck.Driver`, but doesn't embed it yet, so FieldCheck still uses ImageCaptureCore until step 5.
3. **`DriverTransport`,** in Swift, iPadOS only.
   - It opens the user client and implements `transact(command:dataOut:)`, rebuilding the response container that `MTPSession` reads. It sends each call on its own serial queue, not on Swift's thread pool, since a call blocks for a second or more.
   - **Buffer size:** `MTPTransport` gains an internal hint, the size expected back, which `FieldDevice` already has from the fresh object info it fetches before reading. If the hint is too small, the transport sends the read again, once, with the size the driver reported. That's allowed because a read changes nothing.
   - It maps a stalled read to `disconnected` (decision 4).
   - **Tests:** unit tests with a fake user-client connection, covering containers, the hint, the second read and the error mapping.
   - **Built on 2026-11-26,** as `DriverTransport` in `Sources/FieldTapeKit/Device/`, with 15 tests against a fake driver. Not run on hardware. Three things differ from the plan:
     - **No hint in `MTPTransport`.** The transport learns each object's size from the GetObjectInfo answers it carries, which `FieldDevice` fetches fresh before every read, so neither the protocol nor its callers change. A GetPartialObject gets room for its length, and anything else 256 KiB. A read that still doesn't fit is sent once more with room for it, as planned.
     - **It opens the session and numbers the transactions,** which ImageCaptureCore did by itself. OpenSession wasn't in ADR 0002's safety rule 7, so the owner added it on 2026-11-26 (ADR 0002's change log). It's sent once, as transaction 0, and an already-open session is used as it is.
     - **IOKit goes through C.** Swift can't import IOKit on iOS, so three small C functions in `FieldTapeDriverInterface` open the driver's user client, call it and close it, and the package links IOKit.
4. **The two property requests.**
   - `PTPOperation` gains GetObjectPropsSupported and GetObjectPropValue.
   - `MTPSession.object(_:)` sends both before GetObject when its transport asks for them. Only `DriverTransport` asks.
   - **Tests:** the simulated OP-1 answers both, and a test checks the order of requests.
   - **Built on 2026-11-26,** with 7 tests. `MTPTransport` gains `sendsObjectPropertyRequests`, false unless a transport says otherwise, and `DriverTransport` says true. Two choices the plan didn't settle:
     - **The format comes from the session's last GetObjectInfo** of that handle. If there isn't one, as when a write's read-back comes before its info, the session sends a GetObjectInfo first.
     - **A refusal of either request only goes to the log, and the read goes on,** since neither is needed for the read itself. A lost connection still ends it.
     - The simulated OP-1 answers with the 11 properties 1.7.3 lists, in its order, as `read.property-requests` recorded on 2026-11-26.
5. **Finding the OP-1 through the driver, and reads on the iPad.**
   - `DeviceMonitor` watches for the driver's service instead of ImageCaptureCore on iOS and iPadOS (decision 2).
   - `FieldDevice` records which transport it uses, package-only, for FieldCheck's log.
   - FieldCheck embeds the driver.
   - **The owner runs it on the iPad:** FieldCheck's read checks, Explore, and the repeated read of track 4, 100 times, through FieldTapeKit this time.
   - **Built on 2026-11-26.** `DriverMonitor` watches for the driver's service with IOKit's notifications, through the C shim, then opens it, checks its interface version, opens the session and connects a `FieldDevice`. A service that goes is reported disconnected. On iOS, `DeviceMonitor` uses it in place of ImageCaptureCore, so there's no authorization prompt. The driver now also reports the USB product string, as the device's name for `device.identity`.
     - FieldCheck embeds the driver on iOS only, with the `communicates-with-drivers` entitlement and a Settings bundle, and its log says which transport each connection goes through. Its Mac build is unchanged.
     - `DriverMonitor` itself needs IOKit and a real driver, so it isn't unit-tested. The transport under it is.
   - **Passed on the iPad on 2026-11-26:** FieldCheck connected through the driver, level 1 passed 18 of 18 against the 1.7.3 baseline, and the repeated whole read of track 4 worked 100 of 100 at about 17.5 MB/s. `session.implicit` passed but no longer tests what it says, since the transport opens the session: step 7 rewords it.
6. **Writes through the driver, on the iPad.**
   - **The owner runs FieldCheck's write checks and conformance suite** through the driver. They back up and verify before they change anything, and they stop at the first failed check.
   - Then a whole tape is copied off and restored byte for byte, which is the project's first success criterion.
   - **Passed on the iPad on 2026-11-26,** with only FieldCheck's empty-state prompt changed, to mention the driver. The conformance reads passed 19 of 19, the writing conformance 6 of 6, with an archive restored as a tape and over one, each matched by SHA-256, level 2 9 of 9 that ran, and level 3, after a reconnect through the driver, 6 of 6 (PROBE-NOTES.md).
7. **Expectations and documentation.**
   - New ADR 0003 expectations for what the driver relies on:
     - the MTP interface is class 6/1/1, with its bulk endpoints,
     - the two property requests answer OK,
     - and the first-512-bytes read pattern doesn't stall.
   - A DocC article on adding the driver to an app.
   - The CHANGELOG and ADR 0004's change log, updated.
   - **Built on 2026-11-26.** `device.interface`, `read.property-requests` and `read.no-stall` are in level 1, run only through the driver, with `read.no-stall` last and reading the largest track 10 times. `session.implicit` is reworded, and its check records the transport and its OpenSession answer, as fields that vary by host, so the 1.7.3 baseline still matches. ADR 0003's table and change log list them.
     - **The article** is *Adding the Driver to Your App*, linked from the landing page and from *Integrating with Your App*. *Performance* now puts the stall on ImageCaptureCore.
     - **Passed on the iPad on 2026-11-26:** level 1, 21 of 21, with the new checks. The owner then saved a full 1.7.3 baseline from a launch of all three levels through the driver, with the long check, which replaces the old one (PROBE-NOTES.md).

The checks after each step are the package's tests on the Mac and the iOS simulator, and the documentation build. Steps 1, 5 and 6 also need a run on the iPad.

## Risks

- **Writes are unproven** through the driver, and step 1 is there to find out first.
- **No iPhone for now,** nor an iPad without M-series, nor one with the driver off (decision 2). An app sees no OP-1 there, and has no way yet to tell why (decision 5).
- **Two apps that embed the driver** would both match the OP-1. Which one iPadOS picks, and whether the other app can reach the driver, isn't known. It doesn't matter while the owner's apps are the only ones.
- **Distribution:** none of this reaches TestFlight or the App Store unless Apple grants the USB entitlement for vendor ID `0x2367` (ADR 0004).
- **A rare stall still ends the connection:** in mode 2 it happened once in 245 reads. A read loses nothing, but a tape copy would then need the person to reconnect. Resuming a tape copy after a reconnect is still open.
- **More code to own:** a few hundred lines of C++ in the driver, IOKit glue in Swift, and the work of keeping both working across iPadOS updates.
