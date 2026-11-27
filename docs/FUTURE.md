# Future Features

Features FieldTapeKit doesn't have yet, and why each would be worth adding. An entry here isn't a decision: each one still goes through decision-first development (CLAUDE.md), with an ADR when its shape matters. Newest requests first. ADR 0002, section 10, lists what was left out of the API on purpose.

## Requested by apps

### A quick way to read an archive's details

Requested 2026-11-17, by the owner's app, which keeps a cabinet of `.reelarchive` files. **Built on 2026-11-17 as `ReelArchive.details(contentsOf:)`, for `1.0.0-beta.2`** (ADR 0002's change log). What's left is the iPhone run against a real cabinet, which also decides whether a cache is ever needed. The entry stays until then.

**The need:** to list the cabinet, the app needs each archive's details, such as its name, type, length, tracks, firmware and date. The only way to get them is `ReelArchive(contentsOf:)`, which reads and hashes every file in the archive, up to about 500 MB for a full tape. So every launch hashes the whole cabinet again.

**Decided by the owner (2026-11-17), for `1.0.0-beta.2`:**
- **Every archive gets its details read the first time a device sees it.** An app cache only knows what this device has read before, so a transferred, restored or purged archive is read again.
- **That first read is details only:** `tape.json` and `reel.json`, skipping the tracks' data, with no hashing and no check of the files against `reel.json`. A damaged archive lists as if it were fine, until it's opened with `ReelArchive(contentsOf:)`, which every restore needs.
- **No cache yet.** The quick read takes about 30 ms for a full archive on a Mac. A cache, in the app or in FieldTapeKit, waits until listing a real cabinet on an iPhone shows it's needed.
- **A new type,** such as `ReelArchive.Details` from `ReelArchive.details(contentsOf:)`. It's never a `ReelArchive`, so an unchecked archive can't reach a restore.
- The API, confirmed by the owner: `ReelArchive.details(contentsOf:)` returns `ReelArchive.Details`.

**What a fix has to keep:**
- **Restoring still needs a verified archive.** A quick read mustn't produce something that `restoreTape(from:as:conflict:progress:)` or `deleteTape(_:keeping:progress:)` accepts as checked. Either it returns a different type, or those calls check the archive again themselves. `deleteTape(_:keeping:)` already reads an archive again from disk before it deletes anything.
- **It's clear the details are unchecked:** they come from the archive's own `reel.json`, and haven't been matched against its files.

**Open questions:**
- **~~Where `reel.json` is.~~ Answered 2026-11-17: it's cheap to reach in format 1.** Format 1 writes it last, after the four tracks, but Apple Archive's decode stream skips an entry's data when it isn't read. These are times for a full-size archive (four 6-minute tracks, 508 MB), built from the simulated OP-1 and timed in a release build on a Mac with the file already in memory:

  | Reading | Time |
  | --- | --- |
  | The whole file, plainly | 0.07 s |
  | `ReelArchive(contentsOf:)`, reading and hashing everything | 0.24 s |
  | Only the headers, then `reel.json` | 0.03 s |

  Reading only the headers beats a plain read, so the tracks' data isn't read at all. No format change is needed. Not measured yet: an iPhone, reading cold from storage, where the full open will be several times slower.
- **The API's shape.** A static `ReelArchive.details(contentsOf:)` returning a new type? A lazy `ReelArchive` that verifies later? Something else?
- **Where the details are kept** once they've been read, so later launches don't read the archive at all. Each option has to cope with an archive that's moved, renamed, shared or replaced, so whatever is kept is a hint, checked against the archive's size and modification date before it's trusted:
  - **An app cache,** in Application Support, keyed by path, size and modification date. It's invisible to the person, and needs no change to FieldTapeKit. But every app would write the same cache, unless FieldTapeKit offers a helper.
  - **An extended attribute on the archive,** written by FieldTapeKit when it writes or fully opens one. It travels with the file on one volume, and is usually stripped by email or AirDrop, so FieldTapeKit falls back to the full read when it's missing.
  - **A sidecar JSON file next to each archive,** suggested by the owner (2026-11-17). It's instant, and needs no format change. But it gives up the one-file archive ADR 0002 chose so archives survive AirDrop, email and cloud storage:
    - The pair can come apart or go stale.
    - People see two files per tape, and iCloud can sync one before the other.
    - `copyTape` would write two files, both under the never-overwrite rule, with the sidecar named to match the archive's numbered name.
  - The owner hasn't chosen. The agent's lean was the app cache first, as the smallest change, or the extended attribute, if FieldTapeKit should make listing fast for every app.

## Known limits to lift

### Telling an app why no OP-1 shows up

From the driver transport plan, 2026-11-26 (`docs/plans/driver-transport.md`, decision 5). On iOS and iPadOS, FieldTapeKit finds OP-1s only through its USB driver (ADR 0004's change log). So an app sees nothing on an iPhone, on an iPad without M-series, or when the driver is installed but off in Settings, and can't tell which. An app would want to point the person to Settings › Apps › the app › Drivers. It needs a decision on the API, and on whether FieldTapeKit can tell an installed but disabled driver from a missing one.

### The iPhone, and iPads without M-series

Left out on 2026-11-26 by ADR 0004's change log: those devices can't load the driver, and ImageCaptureCore isn't used on iOS any more. Bringing them back means using `ImageCaptureTransport` again there, with its stall, or a fix to the stall from Teenage Engineering or Apple.

**Another app does it (2026-11-27).** Reel, by 24bit Studio, on the App Store, sells a Teenage Engineering expansion as an in-app purchase. It reads from and writes to these devices on the iPhone with no driver (its page, `https://www.reelaudio.app/expansion`):
- **How it connects:** over MTP in file transfer mode, behind the camera permission. The page says that's the only way an app can reach the device's files. That's ImageCaptureCore, as in FieldTapeKit's `DeviceMonitor`, though the page doesn't name it.
- **What it does on the OP-1 Field:** imports and exports tapes, trimmed to the tape's length. It also imports mixdowns, and backs up and restores drum kits. The page says nothing on the device changes unless the person sends something.
- **What the page doesn't say:** anything on speed, large files, stalls, retries, firmware or iOS versions, or checking what it wrote. The FAQ's "Show more questions" wasn't read.
- **It's slow,** by the owner's reading of what they say. One guess is that it reads in small GetPartialObjects, which avoided the stall for us (read-stall-investigation.md, steps 3 and 5). But each piece costs about 54 ms, plus 55 ms for each MB before it in the file. So pieces of 16,000 bytes would take about 15 minutes for a 22 MB track, and about 7½ hours for a full 6-minute track of 127 MB. Pieces of 64 KiB and larger stalled on the Mac. If Reel copies long tapes in minutes, it more likely reads whole files and retries or reconnects after a stall, or uses something we didn't try: ImageCaptureCore's own file download (H8). Its catalog never listed the OP-1's files for us.
- **What would tell:** how long Reel takes to import a tape of known length. Small pieces would take about 15 minutes for a 2-minute track. Whole reads would take seconds, with occasional long waits.

So an ImageCaptureCore route ships on the iPhone. That's a reason to reconsider these devices, if a way of reading there is reliable and fast enough.

**Now testable without code changes (2026-11-27).** `ImageCaptureRoute` is built for iOS again, and FieldCheck chooses it with `-Route imageCaptureCore` (docs/plans/mtp-routes.md, step 6). From `1.0.0-beta.3`, apps can choose it too, with `FieldDevice.connections(through: .imageCaptureCore)` (ADR 0002's change log). On the iPad with the driver turned off, level 1 passed through it the same day. What's left:
- **Runs through it at the scale the driver had:** whole reads of a large track, many times, with and without `-PropertyRequests YES`.
- **The same on an iPhone,** which can't load the driver.
- **A decision** on whether `FieldDevice.connections` uses it on those devices by itself, such as with an automatic route that falls back to it where the driver can't run. `Route` is a struct, so one can be added without a break.

The faster test loop below would cut the cost of those runs. Reel also writes, so what would still set FieldTapeKit apart is the checks: read-back by SHA-256, tracks before `tape.json`, and nothing deleted without a verified copy.

### A simulated OP-1 that connects and disconnects, for apps

From the MTP routes plan, 2026-11-27 (docs/plans/mtp-routes.md, decision 7). `SimulatedRoute` plugs in, unplugs and reconnects simulated OP-1s through the same path as real hardware, and `FieldDevice.connections(through:)` takes one. Both are internal or `package` today. An app would want them to test its own handling of a reconnect, an unplug mid-copy, or an OP-1 that can't be opened, and for SwiftUI previews of those states. It needs:
- a decision on the public API, such as a public `SimulatedRoute` with `plugIn`, `unplug` and `failToOpen`, taking `SimulatedContents`;
- `scripts/check-api.sh --update`, with the owner's yes;
- an ADR 0002 change-log entry.

### Level 1's driver checks through ImageCaptureCore

From the MTP routes plan's step 6, 2026-11-27. `read.property-requests` and `read.no-stall` run only through FieldTapeDriver. With `-Route imageCaptureCore -PropertyRequests YES`, running them would show whether the property requests help ImageCaptureCore too, and how often its whole reads stall. Changing which connections they run on changes ADR 0003's checks, and a stall through ImageCaptureCore would make level 1 fail there. It needs the owner's decision.

### Other Teenage Engineering devices

Seen on 2026-11-27, from Reel's expansion (above). It supports the OP-XY, TP-7 and TX-6 over the same MTP, as well as the OP-1 Field. Its page lists these features:
- **OP-XY:** project backup and restore, sample import and export, and deleting samples.
- **TP-7:** take import and export, and renaming on the device.

FieldTapeKit knows only the OP-1 Field on 1.7.3, so each device would need its own probing:
- its folder rules,
- which standard MTP operations it accepts,
- whether reads stall or slow down further into a file, as on the OP-1,
- and its own expectations and baselines (ADR 0003).

Renaming on the device would need SetObjectPropValue, which isn't among safety rule 7's operations (ADR 0002).

### Writing album sides on the OP-1

Turned off on 2026-11-16, decided by the owner (ADR 0002's change log). `restoreSide` is built and tested in the simulator, and the 1.7.3 profile turns it off. What's known (PROBE-NOTES.md, 2026-11-16):
- A side written over MTP lasts after a reconnect (`album.write-kept`), and a side deleted over MTP comes back.
- Writing a side again, once it was written over MTP in an earlier connection, hangs the OP-1 at SendObjectInfo until it's restarted, at any length (`album.write-again`). A side recorded on the OP-1 can be written over.
- Still to find out: whether a side can be written twice in one connection, and whether anything over MTP, such as the side's ObjectInfo, tells an MTP-written side from a recorded one. Either could let `restoreSide` refuse only the sides that hang.
- **Reopened by the iPad finding:** every side write that hung was on the iPad Pro, from the evening of 2026-11-15 on, and the iPad has since stalled on tapes and readmes too, while the iPhone runs cleanly. So `album.write-again` may be the iPad's stall, not the OP-1's. Retesting side writes from the iPhone would tell, if the owner wants it. Album writing stays off until then.

## Development tooling

### A faster test loop for device experiments

Proposed on 2026-11-27, for when FieldTapeKit goes back to ImageCaptureCore, for the iPhone and the iPads without M-series. Each stall experiment so far has cost the owner a rebuild, an install, a reconnect and a log copied from Downloads. The aim is to leave the owner only one job: leaving MTP mode and entering it again after a stall. The options, fastest first:

1. **A Mac command-line tool for ImageCaptureCore experiments, which the agent can run itself.**
   - **Why the Mac works for this:** the Mac stalled like the iPad did, and the 16 KiB rule held on both. Its system log is the only place a stall has been seen from below (read-stall-investigation.md).
   - **How:** a small tool on `ImageCaptureTransport`, compiled with `xcrun swiftc` like `research/tools/`.
   - **The loop:** with the OP-1 on the Mac in MTP mode, the agent changes code, rebuilds, runs a trial and reads `log show` for `ptpcamerad`.
   - **The limit:** the Mac isn't iOS. Each answer gets one confirming run on the iPad.
   - **A first question:** H8. Does ImageCaptureCore's own catalog ever list the OP-1's files, and can its own download read them without a stall?
2. **Experiments as data in FieldCheck.**
   - A recipe gives the operation, piece size, pauses, repeat count and file. It comes in launch arguments, or as a JSON file copied into the app's container with `devicectl device copy to`.
   - Changing a number then needs no rebuild or reinstall.
3. **The agent installs, launches and collects logs on the iPad.**
   - The tools: `xcodebuild`, then `devicectl device install app`, `devicectl device process launch --console` and `devicectl device copy from`.
   - **This needs a change to the working agreement first:** CLAUDE.md says the human runs device builds. The change would have to give its scope, such as only FieldCheck, only read-only experiments, and only scratch-tape writes the owner asked for. The owner hasn't decided.
4. **Trials that carry on by themselves.**
   - FieldCheck runs a queue of trials and logs each stall with where it happened. Then it waits for the OP-1 to come back and resumes, with nothing to tap.
   - Worth testing alongside: whether a USB-level reset through the driver recovers a stalled OP-1 with no human, such as clearing the stalled endpoint or resetting the port. Reopening the session didn't (H11).
   - **Ruled out:**
     - Power-cycling the port with a switchable hub, because unplugging leaves MTP mode.
     - Switching modes over MIDI, a non-goal.

**Agreed with the owner (2026-11-27):** start with option 1. It still needs its own plan before it's built.
