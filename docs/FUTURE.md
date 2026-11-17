# Future Features

Features FieldTapeKit doesn't have yet, and why each would be worth adding. An entry here isn't a decision: each one still goes through decision-first development (CLAUDE.md), with an ADR when its shape matters. Newest requests first. ADR 0002, section 10, lists what was left out of the API on purpose.

## Requested by apps

### A quick way to read an archive's details

Requested 2026-11-17, by the owner's app, which keeps a cabinet of `.reelarchive` files.

**The need:** to list the cabinet, the app needs each archive's details, such as its name, type, length, tracks, firmware and date. The only way to get them is `ReelArchive(contentsOf:)`, which reads and hashes every file in the archive, up to about 500 MB for a full tape. So every launch hashes the whole cabinet again.

**What a fix has to keep:**
- **Restoring still needs a verified archive.** A quick read mustn't produce something that `restoreTape(from:as:conflict:progress:)` or `deleteTape(_:keeping:progress:)` accepts as checked. Either it returns a different type, or those calls check the archive again themselves. `deleteTape(_:keeping:)` already reads an archive again from disk before it deletes anything.
- **It's clear the details are unchecked:** they come from the archive's own `reel.json`, and haven't been matched against its files.

**Open questions:**
- **Where `reel.json` is.** Format 1 writes it last, after the four tracks. How cheaply Apple Archive can skip past the tracks to reach it isn't known. If it can't, a new archive format could write `reel.json` first. Every later version must still read format 1, and before 1.0.0 a new format needs no major version.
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

### Writing album sides on the OP-1

Turned off on 2026-11-16, decided by the owner (ADR 0002's change log). `restoreSide` is built and tested in the simulator, and the 1.7.3 profile turns it off. What's known (PROBE-NOTES.md, 2026-11-16):
- A side written over MTP lasts after a reconnect (`album.write-kept`), and a side deleted over MTP comes back.
- Writing a side again, once it was written over MTP in an earlier connection, hangs the OP-1 at SendObjectInfo until it's restarted, at any length (`album.write-again`). A side recorded on the OP-1 can be written over.
- Still to find out: whether a side can be written twice in one connection, and whether anything over MTP, such as the side's ObjectInfo, tells an MTP-written side from a recorded one. Either could let `restoreSide` refuse only the sides that hang.
- **Reopened by the iPad finding:** every side write that hung was on the iPad Pro, from the evening of 2026-11-15 on, and the iPad has since stalled on tapes and readmes too, while the iPhone runs cleanly. So `album.write-again` may be the iPad's stall, not the OP-1's. Retesting side writes from the iPhone would tell, if the owner wants it. Album writing stays off until then.
