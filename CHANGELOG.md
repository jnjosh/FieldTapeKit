# Changelog

All notable changes to FieldTapeKit are recorded here, newest first. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and FieldTapeKit follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html), as [ADR 0002](docs/adrs/0002-op1-field-public-api.md), section 11, describes. Pre-releases make no promise about compatibility, so each lists everything that broke, marked **Breaking**. **Known Limits** lists what a release doesn't do yet.

## [Unreleased]

## [1.0.0-beta.3] - 2026-11-27

An app can choose how FieldTapeKit reaches the OP-1: through FieldTapeDriver, or through ImageCaptureCore where the driver can't run, such as on an iPhone. Underneath, each way is now a route behind one monitor, and the public API is checked on every change.

### Added

- **`FieldDevice.Route` and `FieldDevice.connections(through:)`,** to choose the route: `.fieldTapeDriver`, `.imageCaptureCore`, or `.platform`, each platform's own. `connections` is the same as `connections(through: .platform)`, and every listener to a route shares one watch. `Route` is a struct with static values rather than an enum, so later routes won't break an exhaustive `switch`.
- **`FieldDevice.route`,** the route a connection came through, for warnings and support logs.
- **A DocC article, *Choosing a Route*:**
  - when to choose ImageCaptureCore on iOS, and that the app decides, since FieldTapeKit can't tell whether the driver is off or missing;
  - that ImageCaptureCore on iOS needs `NSCameraUsageDescription`, and sees the OP-1 only while the driver is turned off;
  - that it can stall on large reads.
- **An upgrade skill for each release,** in `skills/`. `skills/upgrade-to-1.0.0-beta.3/` moves an app up from beta.2.

### Changed

- **In the iOS simulator, `FieldDevice.connections` yields a simulated OP-1,** a 1.7.3 OP-1 with no tapes, as `FieldDevice.simulated()` makes it. It connects when watching starts, and never disconnects. Before, it yielded nothing there. Nothing changes on a device or on the Mac.
- **`ConnectionEvent.couldNotOpen`'s documentation** covers every route. Through FieldTapeDriver, its underlying error is IOKit's or the driver's.

### Known Limits

- **ImageCaptureCore on iOS hasn't been checked on an iPhone** since it became a route. On an iPad, with the driver turned off, level 1 passed through it, and its known stall on large reads is unchanged.
- **Embedding the driver is checked only in FieldCheck,** which uses FieldTapeKit by local path. An app that adds FieldTapeKit as a package dependency points the driver's header search path into Xcode's package checkout, which hasn't been tried yet.
- **Development builds only** for the driver. TestFlight and the App Store need Apple to grant the USB entitlement for the OP-1's vendor ID.
- **Album writing is off on firmware 1.7.3.**


## [1.0.0-beta.2] - 2026-11-26

The iPad works without the stall. On iPadOS, FieldTapeKit reaches the OP-1 through its own USB driver, FieldTapeDriver, and on an M4 iPad Pro every FieldCheck level and both conformance suites pass through it: 410 whole reads of a 22 MB track with no stall, a tape copied off and restored byte for byte, and a full 6-minute track written and read back.

### Added

- **`ReelArchive.details(contentsOf:)`,** to list archives quickly. It returns a `ReelArchive.Details`, read from the archive's own `tape.json` and `reel.json` while skipping its tracks: about 30 ms for a full 508 MB archive on a Mac, against 0.24 s to open one fully. Nothing is checked, so it's never a `ReelArchive`, and a damaged archive lists as if it were sound until it's opened fully.

- **Every MTP request is logged** to the unified log, under the subsystem `com.jnjosh.FieldTapeKit` and the category `mtp`, so a stall in an app shows which request it was. A request and its answer are info messages. A slow request or a late answer is a notice, and a failure is an error, both kept by the system. No file names or contents are logged. It also logs each object's format and size, how much came back with an unreadable response, and what ImageCaptureCore reports by itself, such as PTP events from the OP-1.

- **FieldTapeDriver, a USB driver for the OP-1 on iPadOS** (ADR 0004), in `Driver/FieldTapeDriver/`. An app embeds it in its own Xcode project, and the person turns it on in Settings. It reads the way libmtp does, which read a 22 MB track 300 times in 300 on an iPad Pro without a stall, against about one stall in three through ImageCaptureCore, and writes about a third faster.

### Changed

- **Breaking: on iOS and iPadOS, `FieldDevice.connections` finds the OP-1 only through FieldTapeDriver.** ImageCaptureCore isn't used there any more, so there's no authorization prompt, but an app without the driver, an iPhone, an iPad without an M-series chip, or an iPad with the driver off finds no OP-1, and nothing says why. macOS still uses ImageCaptureCore.
- **Safety rule 7 lists three more standard MTP operations,** all sent only through the driver: OpenSession, once as it connects, and GetObjectPropsSupported and GetObjectPropValue, which only read, before each GetObject. Nothing vendor-specific is sent, and nothing more is written (ADR 0002's change log, 2026-11-26).
- **A stall ends the connection at once.** On firmware 1.7.3 a stalled request comes back empty after about 60 seconds, and the OP-1 answers nothing more until it leaves MTP mode. FieldTapeKit now treats that as `disconnected`, as it does a timeout, and sends nothing more: no cleanup and no listings, each of which used to wait another 60 seconds. A half-made new tape or file is left in place and listed in `FieldError.changed`. Before, the stalled request threw `deviceRefused`.
- **`FieldError.changed` lists a file whose state isn't known,** when the connection was lost during its write or delete. Before, a delete that got no answer wasn't listed. A restore over an existing tape also no longer drops a new file its cleanup couldn't delete.
- **`disconnected`'s recovery suggestion** says to leave MTP mode on the OP-1 and enter it again.
- **Reading an archive skips the entries it doesn't need,** so `extractTrack(_:to:)` and restores no longer read through every track.

### Documentation Diff

- **Every public declaration has a doc comment,** with its parameters, return value and errors. The known limits are callouts, such as album writing being off on 1.7.3 and the stall in long runs of `contents(of:range:)`.
- **A DocC catalog:** a landing page, `FieldDevice`'s members grouped by task, and nine articles. They cover:
  - Getting Started, and Integrating with Your App.
  - The OP-1 Over USB, and Keeping Music Safe.
  - Testing with the Simulated OP-1, and Handling Errors.
  - Concurrency, Performance, and Firmware and Versions.
- **Adding the Driver to Your App,** a tenth article: the driver's target, its entitlements and signing, the Settings switch, and what an app sees without it. Performance now says the stall is ImageCaptureCore's, on macOS.
- **Code examples are Snippets** in `Snippets/`, compiled by every build. Most run against the simulated OP-1.
- **A README, this CHANGELOG, and [docs/DOCUMENTATION_GUIDE.md](docs/DOCUMENTATION_GUIDE.md).** `scripts/build-docs.sh` builds the docs with their snippets and fails on any DocC warning.

### Changed

- **`FieldError.Code.timedOut`'s documentation** now says it isn't thrown since 2026-11-16.

### Known Limits

- **No iPhone, and no iPad without an M-series chip.** They can't load the driver, and ImageCaptureCore isn't used on iOS any more, so `FieldDevice.connections` finds no OP-1 there, and nothing says why. The same goes for an app that doesn't embed the driver, and for a driver that's turned off.
- **Embedding the driver is checked only in FieldCheck,** which uses FieldTapeKit by local path. An app that adds FieldTapeKit as a package dependency points the driver's header search path into Xcode's package checkout, which hasn't been tried yet.
- **Development builds only.** TestFlight and the App Store need Apple to grant the USB entitlement for the OP-1's vendor ID, which is Teenage Engineering's.
- **A stall through ImageCaptureCore, on macOS,** still comes back empty after about 60 seconds, and nothing answers until the OP-1 leaves MTP mode and enters it again. Through the driver, a stall ends the connection after 5 seconds without data, though none has happened.
- **Album writing is off on firmware 1.7.3.**
- **The API digester reports 4 breaks,** new cases in `PTPOperation` and `MTPError`. Both are `package`, not public, so no app can see them.

## [1.0.0-beta.1] - 2026-11-17

The API is ready to try for real. FieldTapeKit runs on the Mac, and has a safety-rule suite.

### Added

- **`FieldDevice.ConnectionEvent.couldNotOpen(FieldError)`,** for an OP-1 that ImageCaptureCore found but couldn't open. Watching goes on.
- **macOS.** The read-only conformance suite passes on a Mac, and its copies match every earlier run. FieldCheck builds for macOS, without the App Sandbox.
- **The safety-rule suite,** one test group for each rule in ADR 0002, section 6. The simulator can now inject a corrupted read, an unplug mid-transfer, and the OP-1's real transfer speeds.
- **FieldCheck compares each run with its firmware's baseline,** and drafts an ADR for a change or a failure.
- **[docs/RELEASING.md](docs/RELEASING.md),** the checks before tagging a release.

### Changed

- **Before anything is deleted because a copy covers it, the OP-1 is read again and matched to the copy.** That applies to `moveTape`, a restore with `.replace(archivingExistingTo:)`, and `keepingCopyAt:`. This tightens safety rule 2:
  - **Newly refused:** a delete where the second read differs. It throws `verificationFailed`, deletes nothing, and keeps the copy.
  - **The cost:** about 25 seconds more per full tape.
- **A request that gets no answer** is noted as slow after 30 seconds, and waited for until 90 seconds, with no ping. A transport that reports the device gone leaves the session disconnected at once.
- **Breaking: `ConnectionEvent` has a new case,** `couldNotOpen`, so an exhaustive `switch` over the events needs to handle it.

### Known Limits

- **On the Mac and on one iPad, a run of chunked `GetPartialObject` reads of a large file can stall.** The request comes back empty after about 60 seconds, and so does every later request until the OP-1 is reconnected. Whole-file copies haven't stalled on the Mac, and the iPhone hasn't shown it.
- **On the Mac, quit FieldKit,** or the OP-1 never appears. `deviceInUse` isn't thrown: ImageCaptureCore never reports another app holding the OP-1.
- **On the Mac, Image Capture can hold the OP-1 alongside your app,** and its requests can come between FieldTapeKit's.
- **Levels 2 and 3 and the writing checks haven't run on the Mac.**
- **Album writing is off on firmware 1.7.3.**

## [1.0.0-alpha.3] - 2026-11-15

### Added

- **Reading and copying the album:** `album()`, `copySide(_:to:progress:)`, `copyAlbum(to:progress:)` and `side(_:matches:)`. A copy is a WAV file, and `AlbumSideCopy` records what it held.
- **Restoring album sides:** `restoreSide(_:from:conflict:progress:)`, with `SideConflict.replace(copyingExistingTo:)`, or `.replace(confirmed:)` with a `SideReplacement` from `prepareToReplace(_:)`.

### Known Limits

- **Album writing is off on firmware 1.7.3.** Writing a side again, once it was written over MTP in an earlier connection, hung the OP-1 until it was restarted. `restoreSide` and writes to the sides throw `notAllowed`. Reading and copying the album work.

## [1.0.0-alpha.2] - 2026-11-15

### Added

- **Making tapes on the OP-1:** `createTape(named:type:)` and `duplicateTape(_:as:progress:)`.
- **Restoring a tape** under its archived name or a new one: `restoreTape(from:as:conflict:progress:)`.
- **Deleting and moving tapes:**
  - `deleteTape(_:keeping:progress:)` with a matching copy.
  - `prepareToDelete(_:)`, then `deleteTape(_:)`, with a person's confirmation.
  - `moveTape(_:to:progress:)`, which archives a tape and then frees its slot.
- **Restoring over an existing tape,** with `TapeConflict.replace(archivingExistingTo:)` or `.replace(confirmed:)`. It writes the tracks first and `tape.json` last, and from the first delete runs to the end.

### Changed

- **Breaking: `TapeConflict` is a struct,** since two enum cases can't share the name `replace`.

## [1.0.0-alpha.1] - 2026-11-15

The first release: reading the OP-1, writing and deleting its files safely, and taking tapes off.

### Added

- **Finding an OP-1:** `FieldDevice`, an actor, and `FieldDevice.connections`, an asynchronous sequence of connection events.
- **The file layer,** shaped like `FileManager`:
  - **Listing:** `contentsOfDirectory(at:)`, `item(at:)` and `fileExists(at:)`.
  - **Reading:** `contents(of:maximumSize:)`, `contents(of:range:)`, and `copyItem(at:to:progress:)` to a local file.
  - **Writing:** `write(_:to:options:)`, `copyItem(at:to:options:progress:)` and `createDirectory(at:)`.
  - **Replacing and deleting,** with a verified copy or a person's confirmation: `removeItem(at:keepingCopyAt:)`, `prepareToRemove(at:)` and `removeItem(_:)`.
  - Paths match ignoring case, as the OP-1 stores names lowercase, and the folder rules are checked before anything is sent.
- **Reading tapes:** `tapes()`, `tape(named:)` and `tapeSlots()`, with `Tape`, `TapeName`, `TapeType` and `TapeManifest`.
- **Tape archives:** `.reelarchive` files and `ReelArchive`, an Apple Archive of a tape's files checked by SHA-256, with the file type `UTType.reelArchive`.
- **Copying tapes off:** `copyTape(_:to:compression:progress:)`, which reads each track with one request, checks the archive, and never writes over a file.
- **A simulated OP-1** for tests and previews: `FieldDevice.simulated(_:)`.
- **`FieldError`,** one error type with a code, and `changed` listing what was already written or deleted.

[Unreleased]: https://github.com/jnjosh/FieldTapeKit/compare/1.0.0-beta.3...HEAD
[1.0.0-beta.3]: https://github.com/jnjosh/FieldTapeKit/compare/1.0.0-beta.2...1.0.0-beta.3
[1.0.0-beta.2]: https://github.com/jnjosh/FieldTapeKit/compare/1.0.0-beta.1...1.0.0-beta.2
[1.0.0-beta.1]: https://github.com/jnjosh/FieldTapeKit/compare/1.0.0-alpha.3...1.0.0-beta.1
[1.0.0-alpha.3]: https://github.com/jnjosh/FieldTapeKit/compare/1.0.0-alpha.2...1.0.0-alpha.3
[1.0.0-alpha.2]: https://github.com/jnjosh/FieldTapeKit/compare/1.0.0-alpha.1...1.0.0-alpha.2
[1.0.0-alpha.1]: https://github.com/jnjosh/FieldTapeKit/releases/tag/1.0.0-alpha.1
