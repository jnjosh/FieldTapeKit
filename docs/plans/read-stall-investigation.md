# Plan: the read stall, tested from FieldCheck

**Status:** Accepted by the owner on 2026-11-18, all of it, including step 4. Step 2, and step 3's repeated read, were built on 2026-11-25 and have run on the iPad, the iPhone and the Mac. Step 4 was built on 2026-11-25, and is checked only with the simulator. The 16,000-byte repeated read passed 50 of 50 on the Mac and the iPad (2026-11-25 and 2026-11-26).
**Date:** 2026-11-18

FieldCabinet's moves and restores on an iPad stall on a whole-file GetObject of a tape's track 4 (PROBE-NOTES.md, 2026-11-18). From here on the owner tests from FieldCheck, not FieldCabinet. This plan finds the cause, then tries fixes, one step at a time. Each step is committable, and each hardware run is one the owner starts.

## What's known

- **Every stall so far:**
  - Mac and iPad, 2026-11-16 and 2026-11-17: GetPartialObject in a long run of chunked reads.
  - FieldCabinet on the iPad, 2026-11-18: a whole-file GetObject of a track 4, in all three runs.
- **How a stall ends:** ImageCaptureCore answers empty at about 60 s. Every later request on that connection does the same, until the device is removed and found again, sometimes by itself.
- **Twice it was the same 21,172,100-byte recording:**
  - It read fine once, then stalled on the second read.
  - It was sent fine, then stalled on its read-back.
- **No other track has stalled,** including a 21,168,044-byte track 1 next to it.
- **The iPhone has never stalled.** FieldKit on the Mac, which doesn't use ImageCaptureCore, never has either.
- **The OP-1 never freezes.** It resets itself, and it gives a tape folder without `tape.json` a default one when it leaves MTP mode.
- **GetPartialObject isn't in these stalls.** FieldTapeKit sends it only from `contents(of:range:)`, when an app asks, and from `album()`, for each side's 44-byte header. FieldCabinet's three logs have no GetPartialObject at all.
- **FieldTapeKit sends one request at a time,** never overlapping, but each file goes in one request: a full track is one 21 MB transfer.
- **The log shows only FieldTapeKit's own requests.** ImageCaptureCore also talks to the OP-1 by itself. It builds its own catalog of every file when it connects, and updates it when the OP-1 reports a new or changed file, as after a SendObject. FieldTapeKit ignores those callbacks (`didAdd items`, `didReceivePTPEvent`), so none of that traffic is visible.

## What could cause it

| | Cause | What would show it |
| --- | --- | --- |
| H1 | **The host:** the iPad's and the Mac's USB or ImageCaptureCore, not the OP-1 | The same read works from the iPhone |
| H2 | **That file:** something about the 21,172,100-byte recording, its size or its contents, that the OP-1 or the host mishandles | It stalls on its own, on a fresh connection, every time, while other files don't |
| H3 | **Its size alone** | A file of exactly that size with other contents stalls, and the same contents at another size don't |
| H4 | **Where in the file:** the transfer stops at a particular offset | Reading it in 1 MiB chunks stalls at the same chunk each time |
| H5 | **What came before:** how much was read or written earlier on the connection | It reads fine first on a fresh connection, and stalls only after other transfers |
| H6 | **The active tape** | The same file reads when its tape isn't the active one |
| H7 | **ImageCaptureCore's own traffic:** it reads the same file, or the catalog, alongside FieldTapeKit | Its callbacks show it working on that file when the stall starts |
| H8 | **The path, not the file:** raw passthrough with one very large data phase, which the iPhone copes with and the iPad and Mac don't | ImageCaptureCore's own file download reads the same file without stalling |

These aren't exclusive: H1 could combine with H2, H3, H7 or H8. H7 and H8 came from the owner asking whether the approach itself is the problem (2026-11-18).

## Before anything else: keep the cabinet

FieldCabinet's cabinet may hold the only copy of tapes it moved off the OP-1. **Before resetting FieldCabinet, copy every `.reelarchive` in its Documents to the Mac**, with the Files app or Finder, and check they open: `aa extract`, or FieldTapeKit's `ReelArchive(contentsOf:)`. The archive with the 21,172,100-byte track 4 is also what step 3 needs.

## Step 1: read the suspect file alone, today, with no code (H1, H2, H5, H6)

The tape just restored to the OP-1 holds the suspect track 4: it was sent in full, and only its read-back stalled. FieldCheck's Explore tab copies one file with one GetObject.

1. **On the iPad:**
   - Plug the OP-1 into the iPad and enter MTP mode on the OP-1.
   - Launch FieldCheck, and in Explore, open `tapes/`, then that tape.
   - Tap `track_4.wav`, then **Copy to this device**. Do it three times, replugging and entering MTP mode again between tries.
   - Then copy `track_1.wav` the same way, as a control.
2. **The same on the iPhone.**
3. **The same on the iPad again,** but first, out of MTP mode, make another tape active on the OP-1.
4. Send the FieldCheck logs (`fieldcheck-*.txt`), and Console's `com.jnjosh.FieldTapeKit` lines if you have them.

| Result | Points to |
| --- | --- |
| Track 4 stalls on the iPad but not the iPhone | H1 |
| Track 4 stalls on both, every time, and track 1 doesn't | H2 |
| Track 4 reads alone, but stalled after other transfers | H5 |
| It reads once another tape is active | H6 |

### Step 1 so far (2026-11-25)

One iPad run, on 2026-220#01's track 4 instead, three copies on one connection with no replug (PROBE-NOTES.md, 2026-11-25). Two copies worked, byte for byte. The third, the same request, stalled. The archives on the Mac show that 2026-276#01's track 4 also read whole both before and after it stalled.

- **H2 and H3 are ruled out** for these files: the same bytes read fine and then stall.
- **H4 is unlikely:** the stalls in chunked reads were at different offsets.
- **H5 is unlikely as an amount of traffic,** since a stall has come on the first large read. Pauses haven't been tried.
- **H6 hasn't been tested,** but the 2026-11-16 stalls weren't limited to reading a tape.
- **H1, H7 and H8 are left.**

**The iPhone then stalled on its first large read** (PROBE-NOTES.md, 2026-11-25), so H1, as a fault of the iPad and the Mac only, is ruled out. "The iPhone has never stalled", above, no longer holds. H7 and H8 are left, and one that wasn't listed, **H9: the OP-1 or the cable,** which only FieldKit's one clean session points away from. The connection was still stuck after 2 minutes without touching anything.

**FieldKit then copied the same track ten times with no stall** (PROBE-NOTES.md, 2026-11-25), so H9 is unlikely. H7 and H8 are the main suspects.

**The repeated read on the iPad stalled on read 4 in both runs,** with no pause and with 10 s (PROBE-NOTES.md, 2026-11-25). ImageCaptureCore reported nothing by itself during either, which weakens H7 without ruling it out, and a pause didn't help (H5).

**The iPhone stalled on read 1 with no pause, and on read 6 with 10 s** (PROBE-NOTES.md, 2026-11-25). The read number isn't fixed, and ImageCaptureCore reported nothing. Only big reads have stalled first today, so the number of small requests looks less likely.

**The Mac stalled too, and its system log shows what a stall is** (PROBE-NOTES.md, 2026-11-25). The host's bulk read got 901,120 bytes, then nothing for 60 s, and timed out. `ptpcamerad` logged nothing else, which weakens H7 and shows the transfer itself stopped. It brings two more causes:

| | Cause | What would show it |
| --- | --- | --- |
| H10 | **The transfer size:** ImageCaptureCore asks for at least 901,120 bytes in one USB transfer, and FieldKit's libmtp at most 16 KiB. Large transfers may trip the OP-1 | Small GetPartialObjects don't stall, or a Mac tool with large transfers does |
| H11 | **Afterwards:** nothing clears the stuck endpoint, so every later request stalls too | Closing and reopening the session, or another recovery, makes requests answer again |

**Run on the Mac on 2026-11-25** (PROBE-NOTES.md): 1 MiB, 256 KiB and 64 KiB pieces all stalled, each on a 16 KiB boundary of the stalled USB transfer, and reopening the session didn't recover any of the three. So H10 isn't right down to 64 KiB, H11's recovery by reopening doesn't work, and leaving and reentering MTP mode on the OP-1 does.

**Proposed, for the owner to decide:**
- **Run on 2026-11-25: 100 of 100 reads with Homebrew's libmtp worked,** 16 KiB at a time, in one session (PROBE-NOTES.md). So the OP-1 and the Mac can serve this file repeatedly, and the stall depends on how ImageCaptureCore, or FieldTapeKit through it, reads. H9, the OP-1 or the cable alone, is ruled out as a fault that any reader would hit. Which difference matters isn't known.
- **Run on the Mac on 2026-11-25: 50 of 50 passes in 16,000-byte pieces worked,** 200 MiB with no stall, and the Mac's system log had nothing about the OP-1 (PROBE-NOTES.md). So H10 narrows to host USB reads of more than 16 KiB. By chance alone a clean run like it would happen about 7 times in 100, and it hasn't run on iOS.
- **Next run, agreed on 2026-11-25 for the next day: the same test on the iPad.** No code change is needed. It takes about 40 minutes, and FieldCheck doesn't keep the screen awake, so a lock would pause the app and break the run.
  1. On the iPad, set Settings › Display & Brightness › Auto-Lock to Never.
  2. Plug the OP-1 into the iPad and enter MTP mode on it.
  3. Build and run FieldCheck on the iPad from Xcode, with the iPad unlocked.
  4. In Explore, open `tapes/2026-220#01/track_4.wav`. In Repeated read, choose **First 4 MiB, 16,000-byte pieces**, **Read 50 times**, pause **None**, then **Read repeatedly**. Keep FieldCheck in front.
  5. On a stall, FieldCheck ends the run at once with "The OP-1 is no longer connected." Leave MTP mode on the OP-1 and enter it again.
  6. Share the `fieldcheck-<timestamp>.txt` log, and set Auto-Lock back.

  50 clean passes would mean reads of 16 KiB or less avoid the stall on iOS too, and the question becomes how to read that way fast enough. A stall would mean iOS reads differently from the Mac, and fitting each piece in 16 KiB isn't enough there. ImageCaptureCore logged nothing for the earlier iPad stalls, so FieldCheck's log is the evidence.
- **Run on the iPad on 2026-11-26: 50 of 50 passes worked,** 200 MiB with no stall, each pass 45.4 to 45.6 s, about 92 KB/s (PROBE-NOTES.md). So reads of 16 KiB or less avoid the stall on iOS too, and the two clean runs together would happen by chance about 1 time in 200. H10 holds on both. **Next, for the owner to decide:** how to read that way fast enough, in step 5.
- **Built on 2026-11-26, at the owner's yes: what a piece costs at the end of a file.** The repeated read can read the **Last 4 MiB, 16,000-byte pieces**. Every read in pieces now also logs its starting offset and the mean time of its first 10 and last 10 pieces. The number of reads is now a choice of once, 3, 5, 10, 20 or 50. If a piece costs the same all through the file, the 0.17 s is most likely ImageCaptureCore's cost per request, and small pieces through it can't be fast. If it grows with the offset, the OP-1 is seeking, and a piece near the end of a 22 MB track could take over 1 s, so a pass could take about 7 minutes. **The run, on the iPad:**
  1. Set Auto-Lock to Never on the iPad.
  2. Plug the OP-1 into the iPad and enter MTP mode on the OP-1.
  3. Unlock the iPad, then build and run FieldCheck on it from Xcode.
  4. In Explore, open `tapes/2026-220#01/track_4.wav`. In Repeated read, choose **First 4 MiB, 16,000-byte pieces**, **Once**, pause **None**, then **Read repeatedly**. That gives the start's cost on the same connection.
  5. Then choose **Last 4 MiB, 16,000-byte pieces**, **3 times**, pause **None**, then **Read repeatedly**. Keep FieldCheck in front.
  6. If it stalls, leave MTP mode on the OP-1 and enter it again.
  7. Share the `fieldcheck-<timestamp>.txt` log, and set Auto-Lock back.
- **Run on the iPad on 2026-11-26: a piece costs about 54 ms plus 55 ms for each MB before it** (PROBE-NOTES.md). The first 4 MiB took 45.6 s, and the last 4 MiB took 303 s, 3 times, with no stall. 55 ms per MB is the speed of a whole-file read, so the OP-1 most likely reads up to the offset for each piece. A whole 22 MB track in 16,000-byte pieces would take about 15 minutes, so small GetPartialObjects can't be the fix, though they avoid the stall. **Next, for the owner to decide:** the only reader known to be fast with no stall is libmtp's one GetObject in 16 KiB host reads. Through ImageCaptureCore an app can't choose that, so step 5's choice is now between a USB driver, ADR 0001's fallback, and living with the stall. **Proposed in [ADR 0004](../adrs/0004-usb-driver-transport-on-ipad.md)** on 2026-11-26, and accepted the same day.
- **Built on 2026-11-25, at the owner's yes:** one more size for the repeated read, pieces of 16,000 bytes, so each data phase with its 12-byte header fits in one 16 KiB USB read (H10). It's 16,000 rather than 16,372, so the data phase ends in a short packet: an exact multiple of 512 bytes would need a zero-length packet, and a missing one would hang like a stall. It's the only difference an app on iOS can copy. It wouldn't be a fix by itself: each piece costs more further into the file, so a 22 MB track would take about 20 minutes, worked out from the 64 and 256 KiB runs (about 0.17 s per piece at 2 MiB into the file). So it's only a diagnosis.
- **Step 4, failing fast, was built on 2026-11-25,** at the owner's yes. It doesn't depend on that run.
- **Step 4, failing fast,** is worth building whatever the cause.
- **Built on 2026-11-25, at the owner's yes.** The repeated read can read the first 4 MiB in 64 KiB, 256 KiB or 1 MiB pieces, the 1 MiB as the control, after one listing. After a failed repeated read, **Close and reopen the session…** asks ImageCaptureCore to close and open its session, then lists the root. The OP-1 may leave MTP mode, which the confirmation says. The plan was:
- **In FieldCheck:** a repeated read of one file in small GetPartialObjects, 64 KiB and 256 KiB, for H10. Each costs the OP-1 everything before it in the file, so it reads only the first few MiB. Then, after a stall, close and reopen the session, and see whether a small request answers, for H11.
- **If those don't help:** a Mac tool that reads with large and small USB transfers, like FieldKit, to show whether the transfer size is the trigger. It needs prototype mode.
- **After that:** number each request in the log, and add two variants of the repeated read: listings only, and GetObject only, on one handle with no listing. They'd show whether the stall follows the number of requests, the listings or the reads. The Mac's system log during a FieldCheck stall there may show what ImageCaptureCore's process does.
- **Next:** step 2's logging, with step 3's test of ImageCaptureCore's own download pulled forward, so one run tests H7 and H8 together. **The owner said yes on 2026-11-25, but the download can't be tested:** it needs a file from ImageCaptureCore's catalog, and all 20 catalog lines in the probe's logs report 0 media files and 0 items. So step 2 and the repeated raw read were built instead, and the log now gives the catalog's counts on each connection.
- **iPad:** skip the replug and active-tape runs.
- **Step 3:** drop its scratch-tape writes, which test H2 and H3. Keep the repeated read, the pause, and ImageCaptureCore's own download.

## Step 2: make the log show sizes and ImageCaptureCore's own work (FieldTapeKit, small)

- **Sizes:** the log names handles but not file sizes, so step 1's log can't say which file stalled without its listing. Each GetObjectInfo answer would also log its object's format and size, never its name.
- **ImageCaptureCore's callbacks (H7):** log what it reports doing by itself, at info level:
  - items added or removed from its catalog,
  - PTP events from the OP-1, such as ObjectAdded,
  - capability changes and access restrictions.

  Then a stall's log shows whether ImageCaptureCore was busy with the same file.
- No API change.
- **Built on 2026-11-25** (ADR 0002's change log), with the bytes that came back with an unreadable response, and the catalog's counts. In the log these lines start with `·`, and FieldCheck writes them to its own log as they arrive.

## Step 3: a stall lab in FieldCheck (H2, H3, H4)

**Built on 2026-11-25: the repeated read,** on a file's page in Explore, run only when asked. It reads the file up to 50 times, with a listing and one GetObject each time, and an optional pause. It checks that every read gives the same bytes, keeps nothing, and stops at the first failure. The rest isn't built.

A new section in FieldCheck's Validate tab, run only when asked, after showing its plan, like level 2:

- **Reads, any file:** one GetObject of a chosen file, repeated N times with timing, then the same file in 1 MiB GetPartialObject chunks, logging each chunk. If a chunk stalls, its offset is in the log (H4).
- **Writes, scratch tape only:** it writes three files to a scratch tape in `tapes/`, deletes them after, and never touches the owner's tapes:
  - The suspect track's exact bytes, from its archive.
  - The same size, filled with silence (H3).
  - The same bytes, 4,096 bytes shorter.

  It reads each back several times. Each file is written, read back and deleted under the usual safety rules.
- **Two ways to send less at once (H5, H8):**
  - The suspect file read with a pause before it, after a large transfer.
  - ~~The same file read with ImageCaptureCore's own file download, the way Image Capture and Photos read files, instead of a raw GetObject.~~ Not possible while its catalog is empty (2026-11-25).
- **Results** go into FieldCheck's log and report, like the other levels.

The archive comes from the files the owner copied off before resetting FieldCabinet, through a file picker.

## Step 4: fail fast after a stall (FieldTapeKit, a behavior change)

Whatever the cause, FieldTapeKit's handling made it worse. After the empty answer, the restore's cleanup sent a delete and listings that each waited 60 s on a connection that no longer answered. An empty answer to DeleteObject doesn't even say whether the delete happened.

**Proposed:**
- After a request that stalled comes back empty, treat the connection as gone, as for a timeout, and send nothing more.
- The call throws `disconnected`, and `changed` lists what was already changed, including a file whose state isn't known.
- A half-made new tape is left in place, and listed in `changed`, instead of a cleanup being tried.

This tightens safety rule 6, so it's a minor version. Deferred on 2026-11-17, then accepted by the owner on 2026-11-18, after the restore run. **Built on 2026-11-25** (ADR 0002's change log). A stalled request is one that was slow, past 30 s, and came back without a readable response. A quick unreadable answer is still `deviceRefused`. `changed` also lists a file whose write or delete was sent when the connection was lost. Checked with the simulator, which can now stall a request. On hardware, the next stall will show it.

After a stall, FieldCheck's **Close and reopen the session…** now finds the session already disconnected, so its listing fails at once. It ran 3 times, and never recovered, before this change.

## Step 5: fixes to try, once the cause is known

| If | Try | Cost |
| --- | --- | --- |
| H1, the host | Document it as a known limit on that host, and keep FieldCheck's checks on the iPhone | None |
| H2 or H3, a file or a size | Read a file that stalled in GetPartialObject chunks instead, if step 3 shows chunks get through. Read-only, so no safety rule changes | A chunked read of a 21 MB track takes about 12 s, against 1 s |
| H4, an offset | Read up to the offset, then the rest, as two requests | Little, if the offset holds |
| H5, what came before | A pause between large transfers, if step 1 shows recovery takes time | Seconds per transfer |
| H7, ImageCaptureCore's own traffic | Wait for its catalog to settle after a write before reading back, if its callbacks show it reading | A little time after each write |
| H8, the path | Only if its catalog ever lists the OP-1's files, which it hasn't (2026-11-25): read, and maybe write, through ImageCaptureCore's own file transfer, instead of raw GetObject and SendObject. Raw passthrough stays for listing and deleting | A transport change, so a change to ADR 0001. It may also change what the log can see |
| Splitting writes | Not possible: standard MTP sends a file in one SendObject, and partial sends aren't in safety rule 7's operations | |

There are no automatic retries of writes (safety rule 6). Retrying a read after a reconnect would be the app's choice, since a reconnect is a new `FieldDevice`.

## Order

1. Step 1 now, by the owner, with no code.
2. Step 2 and step 4 next, both small FieldTapeKit changes, if the owner accepts step 4.
3. Step 3, guided by what step 1 showed.
4. Step 5, with an ADR 0002 change-log entry, or a new ADR for a transport change.
