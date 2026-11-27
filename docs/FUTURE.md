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

### Writing album sides on the OP-1

Turned off on 2026-11-16, decided by the owner (ADR 0002's change log). `restoreSide` is built and tested in the simulator, and the 1.7.3 profile turns it off. What's known (PROBE-NOTES.md, 2026-11-16):
- A side written over MTP lasts after a reconnect (`album.write-kept`), and a side deleted over MTP comes back.
- Writing a side again, once it was written over MTP in an earlier connection, hangs the OP-1 at SendObjectInfo until it's restarted, at any length (`album.write-again`). A side recorded on the OP-1 can be written over.
- Still to find out: whether a side can be written twice in one connection, and whether anything over MTP, such as the side's ObjectInfo, tells an MTP-written side from a recorded one. Either could let `restoreSide` refuse only the sides that hang.
- **Reopened by the iPad finding:** every side write that hung was on the iPad Pro, from the evening of 2026-11-15 on, and the iPad has since stalled on tapes and readmes too, while the iPhone runs cleanly. So `album.write-again` may be the iPad's stall, not the OP-1's. Retesting side writes from the iPhone would tell, if the owner wants it. Album writing stays off until then.
