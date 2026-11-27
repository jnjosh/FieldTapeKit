# ADR-0004: A USB driver transport on the iPad, to read without the stall

**Status:** Accepted
**Date:** 2026-11-26

- **Builds on:** [ADR 0001](0001-op1-field-ios-transport.md) (ImageCaptureCore transport, accepted), whose fallback this is, and [ADR 0002](0002-op1-field-public-api.md) (FieldTapeKit's API and safety rules, accepted)
- **Evidence:** [research/PROBE-NOTES.md](../../research/PROBE-NOTES.md), 2026-11-25 and 2026-11-26, and [plans/read-stall-investigation.md](../plans/read-stall-investigation.md)

## Context

Large reads through ImageCaptureCore stall on every host tried: the iPad Pro, the iPhone and the Mac. About one whole-file read of a 22 MB track in three stalls. The OP-1's data stops partway through one USB transfer, the host times out after 60 s, and nothing answers again until the OP-1 leaves MTP mode and enters it again. FieldTapeKit now fails fast when that happens (ADR 0002's change log, 2026-11-25), but a tape copy that stops a third of the time isn't something an app can ship.

What the investigation showed:

- **The trigger is host USB reads of more than 16 KiB.** GetPartialObjects of 16,000 bytes, which fit with their header in one 16 KiB USB read, passed 54 of 54 runs on the Mac and the iPad with no stall. 64 KiB pieces and larger stalled.
- **Small pieces can't be the fix.** Each GetPartialObject costs about 54 ms plus 55 ms for each MB before its offset, most likely because the OP-1 reads its file from the start for each one. A 22 MB track in 16,000-byte pieces would take about 15 minutes, against about 1.2 s for one GetObject.
- **libmtp reads the same track fast and without a stall.** It sends one GetObject, then reads the data phase 16 KiB at a time from the host. It read the track 100 times in one session on the Mac, at about 18 MB/s, with no stall.
- **An app can't choose ImageCaptureCore's USB transfer size,** and iOS has no other USB host API for apps. On the iPad, a USBDriverKit driver can do the USB reads itself.

The owner decided on 2026-11-25 that the iPad is FieldTapeKit's main target. The iPhone is nice to have, and the Mac is already covered by Teenage Engineering's FieldKit app. FieldTapeKit's first user is the owner's own app.

### What DriverKit on the iPad needs

From Apple's documentation, WWDC22's "Bring your driver to iPad with DriverKit", and Apple's developer forums, checked on 2026-11-26:

- **Hardware:** an iPad with an M-series chip, on iPadOS 16 or later. The owner's iPad Pro (M4) qualifies. The iPhone can't load drivers at all.
- **Packaging:** the driver is a DriverKit extension inside the app. The person turns it on in Settings › General › Drivers, and the app has to ask them to. It then runs when its device is connected.
- **The app talks to the driver** through a user client, with `com.apple.developer.driverkit.communicates-with-drivers`. Apple's page doesn't say that this entitlement needs approval.
- **The driver needs `com.apple.developer.driverkit.transport.usb`,** which lists the USB devices it may match by vendor ID and other descriptor fields.

**Development is self-service, on a paid account.** Since 2022, every DriverKit entitlement is available in development-signed builds on any paid developer account, without a request. A personal team, the free kind, can't use them. On 2026-11-26 Xcode refused to sign the prototype, because the owner's membership had lapsed, so Xcode treated the team as a personal one. The development USB transport entitlement matches any vendor ID. A development build installs from Xcode on registered devices, which covers the owner's iPad.

**Distribution is a request to Apple, and may not be granted.** TestFlight, ad hoc and App Store builds need the distribution entitlement, requested at developer.apple.com/system-extensions. The form asks for "your company's hardware vendor ID", descriptions of the devices and of the app that installs the driver. Apple ties the grant to the team and to those vendor IDs. Developers on Apple's forums report:
- Waits of weeks to more than two months.
- Approvals for the wrong request.
- Denials of broad requests.

The OP-1's vendor ID, `0x2367`, is Teenage Engineering's, not the owner's. Apple doesn't publish a rule for a vendor ID the requester doesn't own. Its form assumes the requester makes the hardware, so a request may be refused or questioned. **For a side project, distribution should be treated as uncertain until Apple answers a request.**

## Decision

Accepted by the owner on 2026-11-26:

1. **Prototype a USBDriverKit transport on the iPad**, in prototype mode, under `research/` on a `proto/` branch, development-signed. It must answer, in this order:
   1. **Can the driver claim the OP-1 in MTP mode?** iPadOS's own camera stack takes the OP-1 today, and system drivers on iPadOS have been reported to claim standard interfaces before a third-party driver can. If the driver can't take the OP-1, stop here.
   2. **Does one GetObject of the 22 MB track, read 16 KiB at a time from the bulk pipe, work 100 times in one session without a stall,** as libmtp's does on the Mac?
   3. **Is it fast?** The target is near the 18 MB/s of a whole-file read.
   4. **Do the writes and deletes ADR 0002 needs still work,** and does the OP-1 leave MTP mode cleanly when the driver lets go?
2. **If the prototype passes,** add the driver as a second FieldTapeKit transport behind the existing `MTPTransport` seam, on iPadOS only, in a later ADR or a change-log entry to this one. ImageCaptureCore stays the transport on the iPhone and the Mac, with the stall and fail-fast as known limits. FieldTapeKit's public API and its safety rules don't change. Its standard MTP operations gain two reads, GetObjectPropsSupported and GetObjectPropValue, sent before each GetObject as libmtp does (ADR 0002's change log, 2026-11-26).
3. **Ship to the owner's own iPad as a development build,** which needs a paid Apple Developer Program membership and nothing else from Apple. Request the distribution entitlement only if the app is to go to other people. Apple's form expects the hardware maker's vendor ID, so the request may be refused or questioned, and Teenage Engineering's support might help if it is. Keep the ImageCaptureCore path as the fallback if Apple says no.
4. **Report the stall either way:** to Teenage Engineering, with the 16 KiB evidence, since a firmware fix would make all of this unnecessary, and to Apple, as Feedback that ImageCaptureCore's passthrough can't use the small transfers this device needs.

## Alternatives Considered

- **Stay on ImageCaptureCore and live with the stall.** No new code, and it works on all three platforms, but about one large read in three stops and needs the OP-1 taken out of MTP mode and put back. Kept as the iPhone's and the Mac's path, and as the iPad's fallback. Rejected as the iPad's main path.
- **Read through ImageCaptureCore in pieces of 16 KiB or less.** It avoids the stall, but its time grows with the square of the file size: about 15 minutes a track. Rejected.
- **Middle-sized pieces through ImageCaptureCore.** 64 KiB pieces stalled on the Mac, and anything larger than 16 KiB a piece is a USB read of more than 16 KiB. Rejected.
- **Retry after a stall.** Recovery needs the OP-1 to leave MTP mode, which only a person can do, and safety rule 6 allows no automatic retries of writes. A read could be resumed after a reconnect, so it may still be worth having for the iPhone, but it doesn't fix the iPad.
- **ImageCaptureCore's own file download.** Its catalog lists none of the OP-1's files, so it can't be used (2026-11-25).
- **Wait for a firmware fix from Teenage Engineering.** Worth asking for, and decision 4 does, but there's no sign one is coming, and FieldTapeKit can't depend on it.
- **libusb or IOUSBHost on the Mac.** It would fix the Mac only, which FieldKit already covers. Not pursued.
- **USB-over-network or other hardware between the iPad and the OP-1.** It would take away the "no driver, no extra hardware" goal of ADR 0001. Not pursued.

## Consequences

**Positive**
- The iPad, the main target, could copy tapes fast and without the stall, if the prototype shows the driver can claim the OP-1.
- FieldTapeKit's MTP code, PTP containers and safety rules carry over. Only the transport underneath changes.
- Development needs no approval, so the prototype and the owner's own use can start without waiting for Apple, once the team is a paid one.

**Negative / risks**
- **iPad only, and M-series only.** The iPhone and the Mac keep the stall.
- **Distribution may be refused or questioned** for a vendor ID that's Teenage Engineering's. Without it, the app can't go through TestFlight or the App Store with the driver, only as development builds on registered devices.
- **The iPad's camera stack may hold the OP-1** so that a third-party driver can't match it. That is the prototype's first question, and the plan ends there if the answer is no.
- **New code to own:** a DriverKit extension in C++, a user client, and the MTP bulk transfers ImageCaptureCore did for us, such as container framing, timeouts, and clearing a stalled pipe. More code to keep working across iPadOS updates.
- **The person has to turn the driver on in Settings,** once, which the app has to explain.
- **A second transport means two paths to check.** FieldCheck would run its levels on both, and ADR 0003's expectations would say which transport each one was seen on.

## Change Log

- **2026-11-26:** Accepted by the owner, after rewording decision 3: requesting the distribution entitlement doesn't depend on asking Teenage Engineering first. Their support might help if Apple refuses or questions the request.
- **2026-11-26:** The prototype in `research/OP1Driver/` compiles, but Xcode won't sign it: it takes the owner's team for a personal team, which can't use the DriverKit development capabilities. The membership had lapsed without renewing, and the owner renewed it the same day (PROBE-NOTES.md). The decision stands.
- **2026-11-27:** With the membership renewed, the prototype builds and signs with the development DriverKit entitlements, with no request to Apple. Not run on the iPad yet.
- **2026-11-26, first run:** the driver claims the OP-1 on the iPad (question 1) and reads at 18.9 MB/s (question 3), but a whole-file read stalled on the second try with 16 KiB USB reads (question 2). The stall isn't the host's read size alone. The driver's control of the pipes may allow recovery after a stall, which is the next thing to try (PROBE-NOTES.md).
- **2026-11-26, second run:** recovery after a stall cleared the pipes, and the OP-1 answered PTP's Cancel and Get Device Status with OK. But it sent no data for a resumed read, so this kind of recovery doesn't work. A Device Reset or a USB reset are untried (PROBE-NOTES.md).
- **2026-11-26, third run:** after a stall, PTP's Device Reset was accepted, but the OP-1 answered no MTP request afterwards, not even OpenSession. With 3 of 4 whole-file reads stalling, the driver doesn't fix the stall as built. What libmtp does differently on the Mac is the one lead left (PROBE-NOTES.md).
- **2026-11-26, fourth run:** with libmtp's read pattern, 512 bytes first and then 16 KiB, the driver read the track 44 times at about 17.5 MB/s before a stall. That's 1 stall in 45 reads, against 3 in 4 with 16 KiB reads. It's the first sign the driver can beat ImageCaptureCore, but not yet a fix (PROBE-NOTES.md).
- **2026-11-26, fifth run:** with libmtp's whole pattern, GetObjectPropsSupported and GetObjectPropValue before each GetObject and then 512 bytes first, the driver read the 22 MB track 100 of 100 times on the iPad at 17.7 MB/s, with no stall. That's a working answer to all three questions, from one run. Which part of the pattern matters isn't known yet, and the two requests aren't in ADR 0002's list of operations. If they turn out to matter, that list needs a change (PROBE-NOTES.md).
- **2026-11-26, repeat runs:** on two fresh connections, modes 2 and 3 each read the track 100 of 100 times on each, 400 reads and 8.8 GB with no stall. In all, mode 2 has stalled once in 245 reads and mode 3 not at all in 300. The 512-byte first read is most of the fix. Whether the two property requests add anything can't be told from runs of this size (PROBE-NOTES.md).
- **2026-11-26:** the owner chose libmtp's whole pattern (mode 3) for the driver transport: GetObjectPropsSupported and GetObjectPropValue before each GetObject, then 512 bytes first and 16 KiB after. ADR 0002's safety rule 7 now lists the two requests. Decision 2 is reworded to match.
- **2026-11-26:** the owner accepted the plan for the driver transport (`docs/plans/driver-transport.md`), with three decisions that shape how apps embed FieldTapeKit:
  - **The driver's source lives in `Driver/FieldTapeDriver/`** at the repository root. Each app embeds it in its own Xcode project, since SwiftPM can't build a DriverKit extension, and a C target in the package shares its interface header.
  - **On iOS and iPadOS the driver is the only transport,** which changes decision 2: ImageCaptureCore doesn't stay as the iPad's fallback, nor as the iPhone's transport. Its code is kept, unused there, and the Mac keeps using it. ImageCaptureCore isn't consistent, and keeping it working beside the driver would cost more. So FieldTapeKit sees no OP-1 on an iPhone, on an iPad without M-series, or with the driver off, until that's decided again.
  - **A stall through the driver fails fast:** no data for 5 s mid-transfer ends the session with `disconnected`.
- **2026-11-26, writes (step 1 of the plan):** 5 of 5 cycles of making a tape folder, writing the 22 MB track into it, reading it back by SHA-256 and deleting the file and the folder worked through the driver, with SendObject at 9.4 to 10.1 MB/s, against ImageCaptureCore's 7.4 MB/s. The OP-1 then left MTP mode cleanly. That answers question 4, so all four questions have working answers on the iPad (PROBE-NOTES.md).
- **2026-11-26, FieldTapeKit through the driver (step 5 of the plan):** FieldCheck found the OP-1 through FieldTapeDriver with no prompt, level 1 passed 18 of 18, and FieldTapeKit read the 22 MB track whole 100 of 100 times at about 17.5 MB/s. With the prototype, that's 400 of 400 reads through the driver with no stall (PROBE-NOTES.md).
- **2026-11-26, writes through FieldTapeKit (step 6 of the plan):** both conformance suites passed, 19 of 19 reads and 6 of 6 writes, and levels 2 and 3 passed, with a reconnect through the driver between them. A tape was copied off into an archive and restored, as a new tape and over one, byte for byte. Through the driver, every FieldCheck check passes on the iPad (PROBE-NOTES.md).
- **2026-11-26, the plan's last step:** ADR 0003 gains `device.interface`, `read.property-requests` and `read.no-stall` for what the driver relies on, and `session.implicit` is reworded. A DocC article, *Adding the Driver to Your App*, says how an app embeds the driver. With that, every step of `docs/plans/driver-transport.md` is built. Its new checks passed on the OP-1 the same day, in a level 1 run of 21 of 21, saved as the new 1.7.3 baseline for level 1. Then a full baseline, all three levels through the driver with the 6-minute track written at 9.4 MB/s, replaced the old one.
- **2026-11-27, the driver as one route of several** (`docs/plans/mtp-routes.md`): decision 2 stands. FieldTapeDriver is still the only route `FieldDevice.connections` uses on iOS and iPadOS.
  - **What moved:** `DriverMonitor` is now `DriverRoute`, one `MTPRoute` beside ImageCaptureCore's and the simulated OP-1's, and `DeviceMonitor` connects them all the same way.
  - **The read pattern** is now the session's setting, `ReadPattern`, with the property requests first as the driver's default.
  - **FieldCheck can choose ImageCaptureCore on the iPad,** with `-Route imageCaptureCore` and the driver turned off. That makes comparing the two, or bringing back the iPhone, a matter of testing rather than code.
  - **No public API changed,** and `scripts/check-api.sh` now checks that on every change.
  - **On the iPad,** level 1 passed 21 of 21 through the new route, twice, and unplugs and a reconnect were reported (2026-11-27).

