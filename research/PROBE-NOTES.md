# OP-1 Probe notes

Build log for the probe in [ADR 0001](../docs/adrs/0001-op1-field-ios-transport.md), kept so the real app can start from it.

## Status (2026-11-08)

**The iPad and iPhone runs passed: ImageCaptureCore can list and download the OP-1 Field's audio files, with no driver.** Writing and deleting also work on iPad and iPhone: a tape track written back came back byte for byte on both, while preset folders convert what they receive. A written track also survived leaving MTP mode and played on the OP-1, and a 22 MB track wrote byte for byte. Chunked reads up to 1 MiB also passed, though one earlier 1 MiB request hung and that hasn't been reproduced. Still to do: and a checksum comparison with macOS.

| Check | Result |
| --- | --- |
| Parser and command-encoding unit tests | 21 of 21 pass on Xcode 27.2, iOS 27.2 simulator, including the write-test encoding and file choice |
| Run on iPad Pro 11-inch M4, iPadOS 27.2, OP-1 firmware 1.7.3 | **PASS** |
| Tapes and mixdowns listed | Yes: 47 files, 28 folders, 155.6 MB |
| Real audio downloaded | `mixdown/side_a.wav`, 12,235,308 bytes in 0.60 s (about 20 MB/s) |
| Downloaded file valid | Size matches, WAV header agrees with file length, `afinfo` reads 69.4 s of 16-bit 44.1 kHz stereo |
| SHA-256 compared with a copy from macOS | **PASS** (2026-11-08): `mixdown/side_b.wav` downloaded on the iPad and copied with the Mac companion app are identical, 3,992,876 bytes, SHA-256 `9204518b…5f361a97aa` |
| Run on iPhone 17 Pro, iOS 27.0.1 | **PASS**: same 47 files and 28 folders, `applefly.aif` (62 KB) and `mixdown/side_b.wav` (16.1 MB in 0.79 s, about 20 MB/s) at the expected sizes, with file headers that agree |
| Write and delete on iPad | **Works**: `SendObjectInfo`, `SendObject`, and `DeleteObject` all returned OK, and the copy was listed and readable |
| Written file byte-identical | **No, by design of the OP-1**: same size and identical audio, but it edited the preset metadata |
| Large write on iPad | **PASS** (2026-11-08): 22,056,500 bytes written to a tape in 2.99 s (7.4 MB/s) and read back with the same SHA-256 |
| GetPartialObject | **PASS** up to 1 MiB chunks at any offset, before and after a whole read (2026-11-08); one earlier 1 MiB request hung and didn't recur |
| Exact-bytes write of a non-preset file | **PASS on iPad**: a 1,514,988-byte tape track read back with the same SHA-256 |
| Written file survives leaving MTP mode | **PASS on iPad** (2026-11-08): after about 3 minutes out of MTP mode, `tapes/2026-220#02/track_1.wav` was still listed at 1,514,988 bytes |
| OP-1 plays the written track | **PASS on iPad** (2026-11-08): track 1 of tape 2026-220#02 played the copied audio |
| Write back to `mixdown/` | **PASS on iPad** (2026-11-08): `side_b.wav` deleted, written back, and read back with the same SHA-256 |
| Write on iPhone 17 Pro, iOS 27.0.1 | **PASS** (2026-11-07): the same 1,514,988-byte tape track read back with the same SHA-256, in 0.26 s (5.9 MB/s), and the blank track was restored |
| Whole tape copy on iPad | **PASS** (2026-11-08): 2026-220#02 (2 tracks) and 2026-276#01 (4 tracks, 16 clips, 78 MB, about 19 s) each copied onto a blank tape, every track and `tape.json` read back exactly |
| OP-1 keeps a written `tape.json` | **PASS** (2026-11-08): after a reconnect, clips, padding, loop, tempo, mix and tape type were as written; only the playhead and metronome level changed, and the OP-1 showed the copied type and clips |
| Create a tape over MTP | **PASS** (2026-11-08): the folder made with SendObjectInfo alone, filled and played on the OP-1; the OP-1 lowercases its name |
| Delete a whole tape over MTP | **PASS** (2026-11-08): files, then the folder; gone on the OP-1 |
| Largest file tested | 22 MB read and written byte for byte, the largest on this OP-1 |

Evidence is in `probe-results/`. The automatic PASS in the iPad log came from a 44-byte empty WAV, so `side_a.wav` is the real proof there. The probe now skips header-only files and counts `mixdown` as albums, and the iPhone log reflects that.

`side_a.wav` SHA-256: `65c9af35e997d6ea44e3370b90a0ff0473bb967862c275af494d68a0138aeb1a`

`side_b.wav` changed on 2026-11-08, from 16,076,844 bytes to 3,992,876 bytes. The older copy is in `probe-results/iphone-2026-11-03/`, and the current one, matching the Mac backup, is in `probe-results/mac-checksum-2026-11-08/`.

## What the runs showed

The iPhone log matched the iPad on capabilities, session behavior, transaction IDs, data phase, and speed.

- **Hidden from the high-level API:** ImageCaptureCore's catalog reports 0 media files, so raw PTP is required, as the ADR predicted.
- **Session:** ImageCaptureCore's session is enough. OpenSession was never needed.
- **Transaction IDs:** ImageCaptureCore rewrites them. We sent 1 and the response said 13, and the offset stayed at +12, so our value doesn't matter.
- **Data phase:** it arrives without the 12-byte container header.
- **Device:** MTP vendor extension 6, one storage (`0x00010001`). It supports DeleteObject, SendObjectInfo, SendObject, GetPartialObject, and the object property operations `0x9801`-`0x9805`.
- **Listing speed:** the walk took about 0.16 s for 75 objects using one call per object.
- **Layout:** `synth/`, `drum/`, `tapes/<tape>/` (`tape.json`, `track_1`-`4.wav`), and `mixdown/side_a.wav` and `side_b.wav`. Tape tracks are WAV, presets are AIFF, and an empty track is a 44-byte header.
- **Events:** PTP events arrive through the delegate. One logged `0x4006` DevicePropChanged for `0x5001` BatteryLevel.
- **Disconnect:** unplugging or leaving MTP mode reports the device as removed.
- **Permissions:** authorization callbacks fire on a real device after the prompts, and on later launches they return immediately.
- **Folder rules:** each probe run logs every `readme.txt`, which is read-only and shows what each folder accepts.

## Layout

- `project.yml`: XcodeGen spec. `OP1Probe.xcodeproj` is generated from it, so edit the spec.
- `OP1Probe/OP1ProbeApp.swift`: the whole app, as the ADR asked.
- `OP1ProbeTests/PTPParsingTests.swift`: parser tests. The PTP layer is the part to carry forward.

Run commands with `DEVELOPER_DIR=/Applications/Xcode-27.2.0.app/Contents/Developer`, because `xcode-select` currently points at the Command Line Tools, or `simctl`, `devicectl`, and `xcodebuild` won't be found.

Bundle ID `com.jnjosh.OP1Probe`, team `Q285243259`, iOS 17+, iPhone and iPad, Swift 5 language mode.

## Commands

Run these from `research/`, where `project.yml` is.

```bash
xcodegen generate
```

```bash
xcodebuild -project OP1Probe.xcodeproj -scheme OP1Probe -destination 'generic/platform=iOS' -derivedDataPath build -allowProvisioningUpdates build
```

```bash
xcrun devicectl device install app --device <device-id> build/Build/Products/Debug-iphoneos/OP1Probe.app
```

```bash
xcrun devicectl device info files --device <device-id> --domain-type appDataContainer --domain-identifier com.jnjosh.OP1Probe --subdirectory Documents
```

```bash
xcrun devicectl device copy from --device <device-id> --domain-type appDataContainer --domain-identifier com.jnjosh.OP1Probe --source Documents/<log-name>.txt --destination <log-name>.txt
```

Device IDs: iPad `0DE99179-EE7B-5706-B34A-D831AA66C3FB`, iPhone `9457E746-C560-5D0D-AF45-16F49A546E5D`.

## Write test

After a probe run finishes, tap **Tape write test**. It:

1. Picks the first tape whose four tracks are all blank, and the smallest real tape track as the source. On this OP-1 that's `tapes/2026-286#01/track_2.wav` (1.5 MB) into `tapes/2026-220#02/track_1.wav`.
2. Reads the source, then reads the blank track, checks it's a 44-byte RIFF header, and saves and verifies a copy on the iPad. It stops before deleting if any of that fails.
3. Deletes the blank track and sends the source under its name. If the send fails, it tries to put the blank back.
4. Lists the folder, reads the copy back, and compares every byte.

**Large tape test** does the same with the largest tape track, `tapes/2026-220#01/track_4.wav` (22 MB) on this OP-1. It logs read and write speeds. Chunked reads were taken out of it after they hung (below).

**Partial read test** is read-only. On the smallest audio file of at least 64 KiB (`applefly.aif`), it sends five 16 KiB GetPartialObject requests in an order that separates the possible causes: a nonzero offset first, offset 0 twice, the chunk after offset 0, then a skip ahead. It checks each chunk against a whole-file read, stops at the first failure, and then checks the OP-1 still answers.

**The Mixdown write test passed (iPad, 2026-11-08, `probe-results/mixdown-write-ipad-2026-11-08/`).** `side_b.wav` matched the Mac backup, was deleted, written back in 0.81 s (4.9 MB/s), and read back with the same SHA-256. So `mixdown/` accepts writes under its allowed names, and the earlier refusal was the `probe-copy.wav` name.

**Mixdown write test** writes `mixdown/side_b.wav` back to itself, after a confirmation. It reads the file and continues only if its SHA-256 matches the Mac backup from 2026-11-08 (`9204518b…5f361a97aa`), so a restore from the Mac is always possible. It saves and verifies a copy on the iPad, deletes `side_b.wav`, writes it back, retrying once if the send fails, and compares every byte of the read-back. If it fails, restore side B from the Mac backup.

**Chunk size test** is read-only. On the largest audio file, it reads two chunks, at offset 0 and then right after the first, at 64 KiB, 256 KiB, 512 KiB and 1 MiB, with no whole-file read first. Then it reads the whole file, repeats the 1 MiB pair, and checks every chunk against the whole read. It stops at the first failure and checks the OP-1 still answers. If it fails before the whole read, the chunk size is the trigger; if it fails only after, the earlier whole read is.

**The Chunk size test passed (iPad, 2026-11-08, `probe-results/chunk-size-ipad-2026-11-08/`).** On the same 22 MB track, pairs of 64 KiB, 256 KiB, 512 KiB and 1 MiB chunks all returned in 0.02-0.16 s, and so did the 1 MiB pair right after a 22 MB whole read. All 10 chunks matched the whole read. A 1 MiB chunk read at 6.5-9.5 MB/s, slower than a whole read at 19.7 MB/s. So the earlier hang didn't recur under the same conditions, and its cause is unknown. One difference: that run started its reads 2 seconds after connecting, and this one 5 seconds after, but that's only a guess. For the framework, treat any request as able to stall: give each one a timeout shorter than ImageCaptureCore's 60 seconds, then check whether the device still answers and reconnect if not.

**GetPartialObject hung on its second request (iPad, 2026-11-08, `probe-results/large-tape-ipad-2026-11-08/`).** The 22 MB whole read took 1.12 s (19.7 MB/s). The first 1 MiB GetPartialObject at offset 0 returned in 0.06 s with the correct length in its response param. The second, at offset 1 MiB, returned an empty response after 61.6 s, which looks like a timeout. The test stopped before deleting anything, so no tape changed. 

**The Partial read test passed on the iPad (2026-11-08, `probe-results/large-tape-ipad-2026-11-08b/`), twice.** On `synth/slots/8/vibrates.aif` (89,468 bytes), all five 16 KiB requests matched the whole-file read in about 0.01 s each, including a nonzero offset as the first request. So GetPartialObject works with offsets, and the earlier hang must depend on something that run had and this one didn't: 1 MiB chunks, a 22 MB file, or coming straight after a 22 MB whole read.

**The 22 MB write passed (iPad, 2026-11-08, same log).** A new tape made on the OP-1 appeared as `tapes/2026-312#01/` with four 44-byte tracks and a 251-byte `tape.json`. `tapes/2026-220#01/track_4.wav` (22,056,500 bytes) read in 1.12 s (19.7 MB/s), wrote to its `track_1.wav` in 2.99 s (7.4 MB/s), and read back in 1.1 s with the same SHA-256, `9aecf102…ecb69497`. The blank track was then restored. Holding about 66 MB in memory caused no trouble. A whole-file transfer of the largest track works in both directions, so chunked reads are an optimization for the framework, not a requirement at today's file sizes.

**WRITE PASS** means every byte matches. On WRITE FAIL, the log gives the sizes, the number of differing bytes, and the first offset, and both files are saved to Documents. To check that the copy survives, leave MTP mode and return, then tap **Run** and look at the track in the Files tab. **Restore blank track** then deletes the copy and writes the saved header back. The app remembers the track across launches until the restore succeeds.

Results from the iPad run on 2026-11-05 (`probe-results/tape-write-ipad-2026-11-05/`): `track_2.wav` from `tapes/2026-286#01` replaced the blank `track_1.wav` in `tapes/2026-220#02`. `SendObject` took 0.26 s (5.8 MB/s), and the read-back matched: SHA-256 `c02a591887eb7c23bd346ad09952e56a6295f34f4f9c628e3976393cb4be956c`. The restore came 8 seconds later in the same connection and also verified, so the tape ended as it began. This shows delete-then-send works as a replace in `tapes/`. It doesn't show whether the file survives leaving MTP mode or whether the OP-1 plays it.

Survival run on the iPad on 2026-11-08 (`probe-results/survival-ipad-2026-11-08/`): after WRITE PASS, the OP-1 left MTP mode for about 3 minutes. When it came back, the written track was listed at the full 1,514,988 bytes, and the blank was then restored and verified. Two other things changed while it was out of MTP mode:
- **`tape.json` is rewritten by the OP-1:** `tapes/2026-220#02/tape.json` went from 255 to 322 bytes, presumably to describe the new track. `tapes/2026-220#01/tape.json` also changed, from 323 to 319 bytes, though the test never touched that tape, so the OP-1 seems to update tape metadata on its own. The real app shouldn't treat a changed `tape.json` as a conflict, and it doesn't need to write one when replacing a track. The restore didn't put the 255-byte version back, so 2026-220#02's `tape.json` may still describe a track that's blank now.
- **Handles restarted from `0x01`** at the first connection of this run, then continued from `0x4D` after reconnecting. They are per-connection numbers.

The first write test copied a preset. Results from that iPad run on 2026-11-03 (`probe-results/write-test-ipad-2026-11-03/`, with both files):
- `outData` is the bare payload with no container header.
- Raw writes work even though the OP-1 doesn't report `ICCameraDeviceCanReceiveFile`.
- The `SendObjectInfo` response gives storage, parent, and new handle (`0x4C`) in its params.
- A 62 KB send took 0.07 s, which is too small to estimate write speed.

**The WRITE FAIL was the OP-1 editing the preset, not corruption.** `probe-copy.aif` was the same 62,012 bytes as `applefly.aif`, and the difference stayed the same across two reads. All 298 differing bytes are in the `op-1` JSON in the AIFF's `APPL` chunk, and the `SSND` audio is identical. The JSON changed in three ways: `name` went from `applefly` to `probe-copy`, `synth_version: 1` was removed, and `drum_version: 2` was added. The file stayed the same size because the chunk is padded.

`applefly.aif` is 16-bit mono at 22,050 Hz, by its `COMM` chunk, so the OP-1's own presets aren't all 44.1 kHz (found while building step 9b, 2026-11-14).

So the OP-1 reads presets it receives and normalizes them. For the real app:
- Don't verify preset writes with a whole-file hash. Compare the audio and the metadata fields that should survive.
- The filename sets the preset name, so renaming a file renames the preset.
- This run doesn't prove the transport is byte-exact for everything. The bytes outside the JSON matched, but a non-preset file is needed to show that.

**The first WAV attempt was refused (2026-11-05, `probe-results/write-test-wav-ipad-2026-11-05/`).** `SendObjectInfo` for a 12,235,308-byte WAV in `mixdown/` returned `0x2002` General Error, so no file data was sent. The likely cause is the filename, not a read-only folder: `mixdown/readme.txt` says the folder accepts 44100 Hz `.wav` files and allows only the names `side_a.wav` and `side_b.wav`. The `side_a.wav` read matched its 2026-11-03 SHA-256.

**The WAV sent to `drum/user/` was imported as a drum sample (2026-11-05, same folder).** `SendObject` accepted all 12,235,308 bytes, then the listing showed `probe-copy.wav` at 3,532,220 bytes. The file is AIFC (`sowt`, little-endian) with an `op-1` JSON `APPL` chunk, still named `.wav`, and holds exactly 20.000 s of stereo audio. Its 1,764,000 samples are identical to the first 20 seconds of `side_a.wav`. The test reported WRITE FAIL because a whole-file comparison can't apply here. The copy is deleted from the OP-1.

So for the real app:
- `drum/user/` and `synth/user/` import files. They convert them, cap their length, and keep the filename, so a `.wav` there may really be AIFC. Identify files by their contents.
- Each folder has its own write rules, so read the `readme.txt` or encode them in the app, and show a clear error when a write is refused. Tape folders and `mixdown/` state 44100 Hz `.wav` with fixed names (`track_1`-`4.wav`, `side_a.wav`, `side_b.wav`), and `synth/user/` and `drum/user/` state mono or stereo AIFF or WAV (`probe-results/folder-rules-ipad-2026-11-05/`).
- Object handles change between connections (`applefly.aif` was `0x29`, then `0x74`), so never store them.

MTP has no in-place overwrite, so replacing a file means DeleteObject followed by SendObject. This test doesn't cover replacing, because a failed send would lose the original.

## Running the probe

1. Install, open the app once, and accept any permission prompts.
2. Put the OP-1 Field in MTP mode and plug it in. Close Photos' import view first if it's open.
3. The probe runs on its own when the catalog is ready, or after 20 seconds. **Run** repeats it.
4. Each launch writes `probe-<timestamp>.txt` to Documents. It's reachable with the share button, the Files app, or `devicectl`.
5. Downloads land in Documents as `<handle>-<filename>`. Compare the logged SHA-256 with `shasum -a 256` on the same file copied through the macOS companion app, since a matching size alone doesn't prove the file is intact.
6. Tap any file in the Files tab to try a larger transfer, such as a tape track.

**PASS** means tape or mixdown files were listed and one non-empty audio file came back at the expected size. Run on iPad, then iPhone.

## Choices the ADR didn't spell out

- GetObjectHandles parent `0xFFFFFFFF` means root and `0` means every object. The ADR's "all storages, root" call is logged once, then the probe walks each storage folder by folder, because recursive `0` is optional for MTP devices.
- The probe doesn't send OpenSession up front. ImageCaptureCore owns the session, so OpenSession goes out only after a `0x2003` SessionNotOpen, and `0x201E` SessionAlreadyOpen counts as success.
- Whether the data phase includes its 12-byte container header is undocumented, so the header is stripped only when length, type, and opcode all match. The first real run will show which it is.
- GetDeviceInfo also logs whether DeleteObject, SendObjectInfo, SendObject, GetPartialObject, and GetObjectPropList are supported.

## Learned so far

- `xcodegen` and automatic signing work with the existing team; the device build used the wildcard team profile.
- ImageCaptureCore's authorization doesn't work on the simulator: the callbacks never fired on iOS 26.0, and on iOS 27.2 the method is missing and the app crashes. The simulator build now skips ImageCaptureCore. On a device, startup still continues after 15 seconds if no callback arrives.
- The simulator has no USB, so it can only check UI and parsers.
- `devicectl` installs need the device unlocked.
- The SDK headers name no usage-description key for ImageCaptureCore authorization. The camera and photo library strings are a precaution; find out which, if either, the real run needs.

## Product goal

The ideal result of this testing is a Swift framework that any iOS or iPadOS app can use to work with the OP-1. Open source is a possibility, not a decision.

A core feature is backing up whole tapes onto the iPhone or iPad and restoring them to the OP-1 later. Single tracks already round-trip, but whole tapes still need these answered:
- **`tape.json`:** what each field means, and whether the OP-1 accepts one written back or rewrites it from the tracks. The OP-1 updates these files itself, so restored metadata may be replaced.
- **Creating a tape folder:** restoring to a tape that no longer exists means making a `tapes/<name>/` folder through MTP, which hasn't been tried. The OP-1 names tapes like `2026-312#01`, so whether it accepts a folder name the app chooses is also open.
- **Restore order:** whether tracks or `tape.json` should go first, and what the OP-1 does when it sees a half-restored tape.

The first step is read-only: log every `tape.json` during the probe run to document the format. The probe now does this on every run (added 2026-11-08): for each tape it logs the four track sizes, any extra files, and the full `tape.json` text, and saves a copy to `Documents/tape-json/<tape>.json`.

### `tape.json` format (iPad, 2026-11-08, `probe-results/tape-json-ipad-2026-11-08/`)

Five tapes were read: one blank, three with one or two tracks, and 2026-276#01 with all four tracks and 16 clips. All units below were checked against every tape, and every one matched exactly.

- **Track WAVs:** 44-byte header, PCM, 2 channels, 32 bits, 44100 Hz, so 8 bytes per frame. Each file runs from frame 0 to the end of its last clip: `size = 44 + 8 × max(stop)` for that track. Gaps between clips are stored in the file.
- **`clips`:** one entry per region on the tape.
  - `ch`: track, 0-based (`ch` 3 is `track_4.wav`).
  - `start`, `stop`: frames at 44100 Hz.
  - `id`: clip number. Mostly sequential, but 2026-276#01 skips 15, so it's an identifier, not an index.
  - `padding`: four integers, `-1` for unused. The values rise across tapes (27 in the oldest, 115 in a newer one), so they look like references to something stored elsewhere on the OP-1, perhaps sample or edit buffers. Unknown, and the riskiest field for restore.
- **`loop`, `loop_in`, `loop_out`:** loop on or off, and its bounds in frames.
- **`pos`:** playhead position in frames.
- **`track`:** selected track, 0-based.
- **`mixer_params`:** eight numbers. Default `[1,1,1,1,0,0,0,0]`; 2026-276#01 has four levels between 0.6 and 0.91 and four values near ±0.09. These are probably the four track levels and four pans.
- **`tempobpmdecimal`:** tempo × 10 (1200 is 120 BPM, 800 is 80 BPM).
- **`tempometronomelevel`, `tempometronometype`, `temposyncout`, `temposynctype`:** metronome and sync settings.
- **`tape_type`:** the tape machine the tape uses. The user lists four on the OP-1 Field: Studio 4-Track, Vintage 4-Track, Porta 4-Track and Disk Mini. They gave the numbers as 1, 2, 3, 3, which has a duplicate. Since 0 appears on real tapes, the likely mapping is 0-based: 0 Studio, 1 Vintage, 2 Porta, 3 Disk Mini. Seen so far: 0 on 2026-220#01, 2026-276#01 and 2026-286#01, 1 on 2026-220#02, and 3 on the new blank 2026-312#01. The user confirmed 1 (2026-220#02 is Vintage) and 3 (2026-312#01 is Disk Mini) on the OP-1 on 2026-11-08, so the 0-based mapping holds; 0 and 2 are inferred. The OP-1 now has a tape of each type for the next run.
- **`version`:** 1 everywhere.

OP-1 limits, from the user:
- **At most 8 tapes** on the device. A restore that creates a tape must check there's room, and the probe now logs "Tapes: N of 8".
- **Each tape is at most 6 minutes**: 15,876,000 frames, so a track is at most 44 + 8 × 15,876,000 = 127,008,044 bytes. The consistency check flags any clip ending past that.

What this means for backup and restore:
- **A backup must include `tape.json`.** The WAVs hold audio with gaps, but clip boundaries, loop, tempo and mix exist only in `tape.json`. Restoring tracks alone would lose the clip layout; the earlier track write showed the OP-1 rebuilding `tape.json` itself after a track changed.
- **The framework can check a backup is consistent:** every clip's `ch` should name a real track, and each track's size should equal `44 + 8 × max(stop)`.
- **Still to test, on the blank tape:** whether the OP-1 accepts a `tape.json` written over MTP, keeps its clips, and what it does with `padding` values that refer to another tape. Copying a whole tape (four tracks and `tape.json`) onto 2026-312#01 would answer all three.

### Whole tape copy test (passed on iPad, 2026-11-08)

**Whole tape copy** copies the real tape with the least audio onto the blank tape. **Large tape copy** copies the one with the most, today 2026-276#01: four tracks, 16 clips, about 78 MB. The test runs in this order and stops at the first failure:
1. Read the source `tape.json` and check it against the source track sizes.
2. Read the blank tape's four tracks and `tape.json`, check they are header-only with no clips, and save them to `Documents/tape-backup/`, verified on disk.
3. Write each source track with audio, one at a time: delete, send, list, read back, compare. Tracks that are blank on both tapes are skipped.
4. Log the blank tape's `tape.json` as the OP-1 left it after the track writes.
5. Write the source `tape.json` last and read it back. It goes last because the OP-1 rewrote `tape.json` after the earlier track write.

If a write fails, the test puts the blank tape back from the backup. Otherwise **Restore blank tape** does it later; it survives app restarts. The other write tests are disabled until the tape is restored.

After a pass: leave MTP mode, open the copied tape on the OP-1, and check its clips, loop and tempo match the source. Then reconnect. The probe logs whether the OP-1 kept the copied `tape.json` or changed it, and checks every tape's tracks against its clips.

**Both copies passed (iPad, 2026-11-08, `probe-results/tape-copy-ipad-2026-11-08/`).** The source and target were the same tapes both times: the blank Disk Mini tape 2026-312#01 was the target.
- **Whole tape copy:** 2026-220#02 (Vintage, two tracks, 2.4 MB) onto 2026-312#01. Both tracks and `tape.json` read back byte for byte. The user then played it on the OP-1, reconnected, and restored the blank tape, which also verified.
- **Large tape copy:** 2026-276#01 (Studio, four tracks, 16 clips, 78 MB) onto 2026-312#01. All four tracks and the 1,454-byte `tape.json` read back exactly. It took about 19 s: reads at about 20 MB/s and writes at 7.3–7.4 MB/s. The copy is still on 2026-312#01; **Restore blank tape** puts the blank back.

What the OP-1 did with the copied `tape.json`, compared after a reconnect:
- **It kept it.** Clips, `padding`, loop, tempo, mix and `tape_type` all stayed as written. Only runtime state changed: `pos` (the playhead, after playing) and, on the large copy, `tempometronomelevel`, which became 22.955, the same as 2026-286#01, so it may be a global setting.
- **`tape_type` can be set by restore.** 2026-312#01 was made as Disk Mini (3) and became Vintage (1), then Studio (0), from the copied file. The user confirmed on the OP-1 that each copy showed the source tape's type (Vintage, then Studio) and its clips.
- **Copied `padding` values were accepted,** even though they now match another tape's. No problem was seen, but whether two tapes sharing them causes trouble later is untested.
- **Without `tape.json`, the clip layout is lost.** After the tracks were written, but before `tape.json` was, the OP-1 had already rebuilt it on its own: one clip per track from frame 0 to the end of the file, `padding` all `-1`, loop off, and the tape type unchanged. The 16-clip tape became 4 clips. So the order the test uses (tracks first, then `tape.json`) is the right one for restore.
- **A file the OP-1 rewrites mid-session reads back truncated.** The rebuilt `tape.json` came back as exactly 251 bytes, the size listed at the start of the session, cutting the JSON off mid-key. The framework mustn't trust a read of a file the OP-1 may have changed (like `tape.json`) without listing it again or reconnecting. The probe now also logs a fresh GetObjectInfo size and a GetPartialObject read at that point, to see whether either gets the new length.

### Create tape test (create and delete passed on iPad, 2026-11-08)

Restoring a tape that's no longer on the OP-1 means creating `tapes/<name>/` over MTP. **Create tape test** does this with the name typed in the field next to it, by default `PROBE 1-#A`. That name is 10 characters and uses every character the user has seen allowed: A–Z, 0–9, `#`, `-` and space. The field keeps its value, so later runs can try other names, such as lowercase, longer names, or other symbols. Each tape uses one of the 8 slots, so the test needs a free one, and the probe logs the count. The test:
1. Stops if a tape with that name already exists, and logs any characters in the name outside the expected set.
2. Reads the smallest real tape's four tracks and `tape.json` first, so a failed read leaves nothing behind.
3. Sends a folder ObjectInfo (format 0x3001, association type 1, generic folder) with no SendObject, as MTP does for folders, then lists `tapes/`. If no folder with that exact name appears, it logs everything in `tapes/` to show whether the OP-1 renamed it.
4. Logs what the OP-1 put in the new folder by itself, if anything (readme, blank tracks, `tape.json`).
5. Writes all four tracks, including blank ones, then `tape.json`, each read back and compared.

No existing tape is changed. **Delete test tape** deletes the folder's files, then the folder, and checks it's gone. That also tests whether a whole tape can be removed over MTP. The path is saved, so the button survives app restarts.

After a pass: leave MTP mode and check how the OP-1 shows the tape's name, and that it plays like the source. Then reconnect and delete it.

**Creating a tape works (iPad, 2026-11-08, `probe-results/create-tape-ipad-2026-11-08/`).** SendObjectInfo for a folder (format 0x3001, association type 1, the same type existing tapes report) made `tapes/PROBE 1-#A` with no SendObject. The OP-1 put nothing in it at first. All four tracks and `tape.json` (copied from 2026-220#02) read back exactly. The OP-1 then showed and played the tape. After leaving MTP mode, and on every reconnect since:
- **The OP-1 lowercased the folder name** to `probe 1-#a`. Within the session it was still listed as typed. The user's own tape is also stored lowercase, as `abc- 012#-#`, so names are lowercase on disk whatever the display shows. The framework should create names in lowercase, compare them ignoring case, and expect handles and names to change after the OP-1 leaves MTP mode.
- **It added `readme.txt`** (104 bytes), as other tapes have.
- **It kept the written `tape.json`,** apart from the playhead.
- 8 of 8 tape slots are now in use.

**The delete didn't run, because of a probe bug, not the OP-1.** Delete test tape looked for the exact name `PROBE 1-#A`, didn't find `probe 1-#a`, and cleared its record without sending DeleteObject. It's fixed: tape names now match ignoring case, including the check that the name isn't taken. The handle is read from a fresh listing. The button names the tape and asks before deleting. If the record is gone, the button falls back to a tape named like the name field.

**Deleting a whole tape works (iPad, 2026-11-08, second log in the same folder).** After the fix, Delete probe 1-#a deleted the six files (`tape.json`, `readme.txt` and four tracks) and then the folder, each with response OK, in 0.06 s. `tapes/` no longer listed it, leaving 7 of 8 tapes, and the user confirmed it was gone from the OP-1. Whether DeleteObject on a folder that still has files would delete them too is untested; deleting the files first works.

Tape names (from the user): A–Z, 0–9, `#`, `-` and space look allowed. The maximum length is unknown. The user's sample tape is stored as `abc- 012#-#`, 11 characters. The maximum length is still unknown.

Correction (2026-11-08): an earlier note here said `mixdown/side_b.wav` had changed to 3,992,876 bytes. It hadn't: that is the size of the Mac backup it already matched, and the 16 MB figure came from an older copy. The Mixdown write test still applies.

## Chunked reads get slower with the offset (FieldCheck, iPad, 2026-11-13)

This came from FieldCheck, not the probe, which is frozen. It's recorded here because it's a device behavior. The evidence is in `firmware/1.7.3/runs/`.

**Each GetPartialObject takes longer the further into the file it starts.** FieldCheck's level 1 `read.speed` reads the first 16 MiB of the largest tape track in 1 MiB chunks, in order.
- **First run (`fieldcheck-2026-11-13T134837Z`):** 16 MiB in 8.5 s, 2.0 MB/s. That's far below the 6.5–9.5 MB/s the probe measured for 1 MiB chunks, but the probe only ever read the chunks at offsets 0 and 1 MiB.
- **Second run, with each chunk timed (`fieldcheck-2026-11-13T135316Z`):** the same 2.0 MB/s, and the chunk times rise steadily: 62, 161, 221, 276, 333 ms… up to 960 ms for the chunk at 15 MiB. That's about 58 ms more for each MiB of offset, or about 18 MB/s, close to the whole-file read speed of about 20 MB/s.

So a read seems to cost about what reading the file from its start up to the end of the chunk would. The likely explanation is that the OP-1 reads from the start of the file every time, rather than seeking. That's an inference from the timings; the cause can't be seen over MTP.

What it means:
- **Reading a file in 1 MiB chunks takes time that grows with the square of its size.** For a full 6-minute track (127 MB), the formula gives about 7 minutes, against about 6 s for one GetObject. The first 16 MiB already take 8.5 s in chunks, against under 1 s whole.
- **Larger chunks help only partly.** With 16 MiB chunks, the formula gives about 35 s for 127 MB.
- **GetObject is linear, but holds the whole file in memory:** up to 127 MB for one track. The probe held about 66 MB with no trouble.
- **Every chunked read before this was small or near the start of a file,** so nothing earlier showed it. The one 60-second hang (2026-11-08) was a 1 MiB read at offset 1 MiB, so this doesn't explain it.

**Decided by the owner (2026-11-13): FieldTapeKit won't read large files in 1 MiB GetPartialObject chunks.** Both runs showed it's about 10 times slower than a whole-file read over the first 16 MiB, before any extrapolation.

Still open, and decided before step 7 of the plan:
- **What replaces them:** one GetObject, larger chunks, or a mix. ADR 0002 changes then, as one decision.
- ~~**Whether the cost grows with the offset or with the number of requests.**~~ Answered on 2026-11-14, below: the offset.
- **Past 16 MiB, the figures are extrapolated,** and iPhone and macOS weren't measured.

**The cost grows with the offset, not the number of reads (FieldCheck `read.cost`, iPad, 2026-11-14, `firmware/1.7.3/runs/fieldcheck-2026-11-14T172405Z`).** On the same 22 MB tape track:
- **The same 1 MiB chunks read in reverse,** last chunk first, still rose with the offset: 105 ms at offset 0, up to 918 ms at 15 MiB, about 56 ms per MiB. In order they rose by about 58 ms per MiB. A cost per read would have made the reverse times fall with the offset instead.
- **One GetPartialObject for all 16 MiB from offset 0** took 0.87 s, 19.2 MB/s, against 8.5 s in 1 MiB chunks.
- **One GetObject of the whole 22,056,500-byte track** took 1.17 s, 18.8 MB/s, and matched the chunks.

So a read costs about what reading the file from its start to the read's end would, at about 19 MB/s, however it's split. Reading a whole file once is linear. Reading it in pieces costs time that grows with the square of its size. A small read near the end of a large file costs nearly a whole read: about 6.7 s near the end of a full 127 MB track, if the rate holds that far. GetObject also worked on a 22 MB track, which partly answers the question below about full-size tapes.

**FieldTapeKit's copies match the probe's (FieldCheck conformance suite, iPad, 2026-11-14, `firmware/1.7.3/runs/fieldcheck-2026-11-14T213915Z.txt`).** `copyItem` read `mixdown/side_a.wav` and `tapes/2026-220#01/track_4.wav` with one GetObject each, read the copies back, and logged SHA-256s that equal the ones the probe recorded for the same files with its own code: `65c9af35…138aeb1a` (2026-11-03) and `9aecf102…ecb69497` (2026-11-08). The copies pulled to the Mac hash the same. Neither file changed in between.

## Level 2's scratch writes (FieldCheck, iPad, 2026-11-15)

FieldCheck's first level 2 run passed all 8 checks in 8.2 s (`firmware/1.7.3/runs/fieldcheck-2026-11-15T023343Z`, log `fieldcheck-2026-11-15T023305Z.txt`). It was FieldTapeKit's first write to the OP-1, through its public file layer: steps 8 to 10 of the plan, on hardware.
- **A 15-character tape name was taken:** `FIELDCHECK #1-2` was made with SendObjectInfo alone, listed as `fieldcheck #1-2`, a folder with association type 1 and nothing in it.
- **Writes are exact:** a new tape's 250-byte `tape.json` and four 705,644-byte tone tracks read back byte for byte. `track_5.wav` was refused with 0x2002, as in 2026-11-05's `mixdown/` refusal.
- **The rebuild and the stale size, again:** after the tracks were written, `tape.json` read back different, still listed and read at the 250 bytes written. That's what the probe saw on 2026-11-08, now in a single session with no restore around it.
- **Both kinds of replace worked:** `track_1.wav` was replaced keeping a copy, and the copy has the first tone's SHA-256 (`0b22dc9e…`). Then the stale `tape.json` was replaced through a confirmation, with the generated one, and read back exactly.
- **New: `synth/user/` keeps 6 seconds.** The same 25-second, 16-bit stereo WAV came back as AIFC with the samples sent, cut to exactly 264,600 frames (6.000 s) in `synth/user/`, and to 882,000 (20.000 s) in `drum/user/`, as on 2026-11-05. The drum copy is 3,532,220 bytes, the same size as the probe's.
- **New: a converted preset keeps its WAV format code.** Both converted files were still listed as WAV (0x3008), though they hold AIFC. So a file's format code in a preset folder says what was sent, not what's stored.
- **Deleting presets worked,** one with a copy and one with a confirmation.
- **Free space followed the writes closely.** It fell 7,414,784 bytes for 7,414,918 written, and after the presets were deleted it was 2,823,168 below the start, for the scratch tape's 2,823,150. Both changes are multiples of 512 and within 512 bytes of what was written, so free space may count in 512-byte units. One run isn't enough to say.

The scratch tape stays on the OP-1 until it's deleted with FieldCheck's **Delete FieldCheck's content**, or by level 3 once step 12 exists. After that first run it was deleted with the button, but that log was lost.

**A second run, with the cleanup recorded (2026-11-15, `firmware/1.7.3/runs/fieldcheck-2026-11-15T035517Z`, log `fieldcheck-2026-11-15T035505Z.txt`).** All 8 checks passed again in 8.0 s, with every figure the same as the first run's, free space included.
- **Deleting the scratch tape works:** **Delete FieldCheck's content** reported `delete.files-then-folder` passing. Its 5 files were deleted first, then its folder, and the tape was gone, in 0.1 s.
- **Deleting gives the space back exactly.** Both runs started at 6,285,685,760 bytes free, so the first run's cleanup returned all 2,823,168 bytes the scratch tape had taken.
- **A converted preset differs between runs by one byte.** The OP-1 writes an `mtime` into the JSON in the preset's `APPL` chunk. It was `1794692000.0` in the first run and `1794697000.0` in this one, the same size and samples otherwise. Read as Unix time, those are 21:33:20 and 22:56:40 UTC on 2026-11-14, about five hours before each run. That fits the OP-1's clock being on US Eastern local time. (They looked rounded to 1,000 seconds, but the next run's was `1794697625.0`, so they aren't.) So a byte-for-byte check can't compare one converted preset with another, which is one more reason the preset read-back checks samples. The kept `track_1.wav` copy again has the first tone's SHA-256.

## Level 2 with the long check (FieldCheck, iPad, 2026-11-15)

Level 2 with step 11b's checks, and the long check asked for: 10 passed and 1 didn't run, in 37.8 s (`firmware/1.7.3/runs/fieldcheck-2026-11-15T040647Z`, log `fieldcheck-2026-11-15T040612Z.txt`). Every check from 11a saw the same figures as the two runs before, free space included.
- **A full 6-minute track works both ways.** `track_2.wav` was replaced with 127,008,044 bytes, the most a track can hold. The send took 17.0 s, 7.5 MB/s. The whole file then read back byte for byte in one GetObject, twice: once in the write's own check and once by FieldCheck, in 6.1 s, 20.7 MB/s. This is the first full-size transfer in either direction, and nothing stalled. Then the 2-second tone and `tape.json` were put back, and the scratch tape ended as in the other runs.
- **Memory:** FieldCheck went from 292.7 MB before the long check to a peak of 543.3 MB, about 250 MB more, or two copies of the track: the one sent and the one read back. The peak is the app's highest since launch, so it's an upper bound for the check.
- **Write speed (`write.speed`):** 7.3 MB/s over all 5 audio writes, timed as each write less a read of the same file. The 705,644-byte tracks managed about 4 MB/s each (153–185 ms), so a small write's time is mostly the fixed cost of its requests, not the data. 7.5 MB/s for the full track matches the probe's 7.4 MB/s on a 22 MB track (2026-11-08).
- **The album wasn't touched:** both sides have audio, so `album.write-exact` didn't run.
- **The space came back exactly.** Free space after the writes, and after cleanup, was the same as in the runs without the long check, so replacing a 127 MB track with a 705 KB one gave all of it back.
- **The preset's `mtime`** was `1794697625.0` this time: 23:07:05 read as UTC, during the run, in US Eastern time. All three runs' values are within a minute and a half of their run, but the first was 23 seconds before its run started and the second 83 seconds after, so how the OP-1 sets it isn't clear.
- **Cleanup:** **Delete FieldCheck's content** passed `delete.files-then-folder` again, in 0.1 s. The kept `track_1.wav` copy has the first tone's SHA-256.

## The OP-1 cuts tape names to 12 characters (FieldCheck, iPad, 2026-11-15)

FieldCheck's first level 3 run (`firmware/1.7.3/runs/fieldcheck-2026-11-15T042019Z` for level 2, `...T042129Z` for level 3, log `fieldcheck-2026-11-15T041948Z.txt`). Level 2 passed 9 checks, with the same figures as before, and left level 3 waiting. The owner left MTP mode and entered it again, and level 3 found no `tapes/fieldcheck #1-2`, so it ran nothing.
- **The tape was there, renamed `fieldcheck #`.** The owner found it in FieldCheck's Explore tab. Free space after the reconnect was exactly level 2's figure with the tape on the OP-1, so its 2.8 MB were still there.
- **So the OP-1 keeps 12 characters of a tape's name.** It took the 15-character name over SendObjectInfo, listed it whole for the rest of the session, then cut it to its first 12 while out of MTP mode. It wasn't the `#`: the probe's `probe 1-#a` kept what followed its `#` (2026-11-08). That name had only 10 characters, which is why the cut wasn't seen before.
- **Not yet known:** what happens when two names cut to the same 12 characters, and whether the OP-1's own name editor stops at 12. FieldTapeKit now refuses new names over 12 (ADR 0002), so it can't cause either.
- **A FieldCheck gap it showed:** level 3's refusal cleared the waiting level 3, and the cleanup offer looked only for FieldCheck's own names, so FieldCheck lost track of the cut tape. Both are fixed. The owner deletes `fieldcheck #` on the OP-1.
- **Write speed with small tracks only:** 4.1 MB/s for the four 705,644-byte tracks, as in the long-check run, so the fixed cost per write holds.

## Level 3 passes, and a folder deletes with its files (FieldCheck, iPad, 2026-11-15)

Levels 2 and 3 with the 12-character scratch tape (`firmware/1.7.3/runs/fieldcheck-2026-11-15T043147Z` and `...T043206Z`, log `fieldcheck-2026-11-15T043130Z.txt`). The owner deleted `fieldcheck #` on the OP-1 first. Level 2 passed 9 checks, and the 2 not run were the long check and the album. The owner left MTP mode and entered it again about 3 seconds later, and level 3 passed all 6 checks in 0.9 s.
- **Names:** `fieldck #1-2` (12 characters) was kept, and `fieldck #2-13` (13) came back as `fieldck #2-1`, its first 12. So the cut is at 12, confirmed both ways.
- **Handles:** all 6 of the scratch tape's objects had new handles.
- **`readme.txt`:** the OP-1 added one of 104 bytes, the same size as on the probe's tape (2026-11-08).
- **Kept:** all four tracks read back byte for byte, and `tape.json` was unchanged, `pos` and `tempometronomelevel` included. `pos` stayed 0, so the tape probably wasn't played.
- **New: DeleteObject on a folder deletes its files too.** One DeleteObject on the scratch tape's folder, with its 6 files in it, was answered OK. The folder was gone, and GetObjectInfo on each file's old handle was refused, so nothing was left behind. This settles `delete.folder-with-files` on 1.7.3. FieldTapeKit still deletes files first, and step 18 decides whether to change that.
- **Deleting files then the folder** also passed again, on `fieldck #2-1`.
- **Free space** fell by within 512 bytes of what was written, as in every earlier run: 10,237,952 for 10,237,744, now with two tapes.

## The three-level baseline (FieldCheck, iPad, 2026-11-15)

One launch ran level 1, the conformance suite, level 2 with the long check, and level 3 after a reconnect, then saved them as `firmware/1.7.3/baseline.json` (format 2, one section per level; log `firmware/1.7.3/runs/fieldcheck-2026-11-15T161548Z.txt`, with the level 2 and 3 reports beside it). Everything passed, and only `album.write-exact` didn't run, since both sides have audio.
- **Nothing moved since the earlier runs.** Level 1 matches the previous baseline on every field that doesn't vary: the chunk times again rose from 61 to 959 ms, at 1,974 KB/s against 1,976. The long check sent at 7.5 MB/s and read at 20.7 MB/s, with the same memory peak, 543 MB. Free space, the preset caps, the 12-character cut and the folder delete all came out as before.
- **The conformance copies** of `mixdown/side_a.wav` and `tapes/2026-220#01/track_4.wav` have the same SHA-256s as the probe's and 2026-11-14's.
- The level 1 report file wasn't kept from this launch, but its results are in the baseline and the log.

## FieldTapeKit lists the tapes (FieldCheck conformance suite, iPad, 2026-11-15)

Step 13's tape layer, through the conformance suite (log `firmware/1.7.3/runs/fieldcheck-2026-11-15T163827Z.txt`): 17 of 17 passed. `tapes()` listed the 3 folders in `tapes/`, and `tapeSlots()` counted 3 of 8. All three are sound, Studio (type 0), with every track matching its clips:
- **2026-220#01:** track 4 only, 62.5 s. Its last clip ends at frame 2,757,057, as in the `tape.json` the probe logged on 2026-11-08, and `track_4.wav` is 44 + 8 × that.
- **2026-276#01:** all four tracks, 1:00.
- **2026-286#01:** tracks 1 and 2, 4.3 s, ending at frame 190,145 as on 2026-11-08.

So none of the three has changed since the probe read them. Each manifest's bytes equal `tape.json` read on its own, and `tape(named:)` gives the same tape as `tapes()`. The conformance copies of `side_a.wav` and `track_4.wav` have the same SHA-256s as every earlier run.

## Copying a tape off, and the memory it leaves (FieldCheck conformance suite, iPad, 2026-11-15)

Step 15's `copyTape`, through the conformance suite from a fresh launch (log `firmware/1.7.3/runs/fieldcheck-2026-11-15T193102Z.txt`): 18 of 18 passed. It copied 2026-276#01, the largest tape (four tracks of 21.2, 18.0, 18.0 and 21.2 MB, 16 clips), in about 4.3 s into a 78,328,519-byte `.reelarchive`. On the Mac, `aa extract` took the archive apart. Every track's SHA-256 matched the one logged, and every track is 44 + 8 × the end of its last clip in the archived `tape.json`. The other copies matched every earlier run.

**Memory, logged after each check:**
- FieldCheck started at 23.6 MB, so it's small at rest. The 300 MB seen before the long check on 2026-11-15 wasn't FieldCheck at rest.
- After `copyTape` returned, it held 153.6 MB, 129 MB more than before, though only one 21 MB track should be in memory at a time, and only during the copy.
- Copying `side_a.wav` (12 MB) after it brought it down to 132 MB. Copying `track_4.wav` (22 MB) then took it to 199 MB, about three times the file's size.
- On the Mac's simulator, copying an 84 MB simulated tape three times in a row kept about 2 MB in all. So FieldTapeKit's own code doesn't keep the data. What stays comes from the ImageCaptureCore path: its own buffers, or the `NSData` it returns being released late.
- **It levels off (three runs in one launch, log `fieldcheck-2026-11-15T193457Z.txt`).** After each copy of the 78 MB tape, FieldCheck held 151.9, then 148.9, then 132.6 MB. It never grew by the tape's size. Between runs it fell to about 112 MB, and early in the third run, with nothing transferring, to 47.4 MB. The highest it reached was 194.1 MB. So the ImageCaptureCore path keeps transferred data for a while and releases it later: a bounded cost of up to about 170 MB over the app's own, not a leak. All three copies had the same track hashes.

## A deleted album side comes back after a reconnect (the owner, macOS companion app, 2026-11-16)

**The OP-1 can't empty a side itself:** there's no way to clear or delete one on the device, only to record over it. So a side is never empty unless it was never recorded, and FieldCheck's `album.write-exact`, which needs an empty side, has never run on this OP-1.

**A side deleted over MTP was back after leaving MTP mode.** The owner deleted a side with the macOS companion app over MTP. The delete looked like it worked, but after leaving MTP mode and entering it again, the file was there again. No log was kept, and whether it came back with its old contents hasn't been checked, though nothing else could have made it.

**What it suggests, not yet shown:** the OP-1 keeps the album itself and rebuilds `mixdown/` from it when it leaves MTP mode, as it rebuilds `tape.json`. If so, a side written over MTP might also be replaced by the OP-1's own copy after a reconnect. The probe's 2026-11-08 mixdown write can't tell: it wrote `side_b.wav` back with the same bytes, and checked them only in the same session. FieldCheck now checks it across a reconnect (`album.write-kept`, ADR 0003).

## A written side lasts, but putting it back hung (FieldCheck levels 2 and 3, iPad, 2026-11-16)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-16T035757Z.txt`, with the level 2 report `fieldcheck-2026-11-16T035851Z` and the level 3 report `fieldcheck-2026-11-16T035919Z`.

**Level 2 passed 10 of 10.** Its new last check copied side B (3,992,876 bytes) into `level2-2026-11-16T035851Z/side_b before level 2.wav` and verified it, then wrote FieldCheck's 2-second tone (352,844 bytes) over side B with `restoreSide`, and read it back byte for byte. The copy pulled to the Mac has SHA-256 `9204518b…5f361a97aa`, the same as the probe's 2026-11-08 backup and step 20's run, so side B can be put back exactly.

**A written side lasts after leaving MTP mode.** After the reconnect, free space was 6,283,678,720 bytes: level 2's 6,280,039,424 before the album step, plus 3,992,876 for side B, less 352,844 for the tone, is 6,283,679,456, within 736 bytes. So the OP-1 kept the tone, not its own side. The owner then played side B on the OP-1 and heard the 2-second tone. So `album.write-kept` holds on 1.7.3, and the 2026-11-16 delete that came back was the OP-1 refilling a missing side, not rebuilding a written one.

**Putting side B back hung.** Level 3's tape checks passed 6 of 6. Then `album.write-kept` stopped with "The OP-1 disconnected during this check": a request got no answer in 30 s, and the ping after it none in 5 s (level 3 took 37 s). The iPad logged no disconnect, so the OP-1 stopped answering MTP while still attached, as on 2026-11-08. Which request hung isn't known: the report kept only the disconnect. Side B still holds the tone. FieldCheck now traces every MTP request when it puts a side back, and offers that for a side holding its tone.


## Putting side B back hangs at SendObjectInfo (FieldCheck, iPad, 2026-11-16)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-16T040711Z.txt`, FieldCheck's new "Put Side B back", with every MTP request traced.

**The OP-1 stopped answering at SendObjectInfo.** The reads all answered in under 30 ms. `DeleteObject 0x43`, side B holding the 352,844-byte tone, answered OK in 3 ms. Then `SendObjectInfo` into `mixdown/` (parent 0x41, a 78-byte dataset announcing 3,992,876 bytes for `side_b.wav`) got no answer in 30 s, nor a ping in 5 s. The OP-1 had to be restarted, as after level 3. **After the restart, side B was the tone again:** the OP-1 refilled the deleted side from its own album, which holds what was last written to it.

**What's the same in the two hangs, and what worked:**
- Both hung putting the 3,992,876-byte side B over the 352,844-byte tone, as the first write after a reconnect.
- Writes that worked: the probe's side B over itself at the same size (2026-11-08), and level 2's tone over side B, shorter, after several other writes in the session.
- So a side growing longer than the one it replaces, or a side being the first write after a reconnect, are both still possible causes. Neither is shown.

**Not the first write after a reconnect (log `fieldcheck-2026-11-16T041259Z.txt`).** With a warm-up first, in the same connection, `drum/user/fieldcheck.wav` was written and deleted without trouble: SendObjectInfo answered in 2 ms, SendObject sent 4,410,044 bytes in 2.4 s, and the read-back and delete answered. Then side B's delete answered OK in 2 ms, and its SendObjectInfo hung the same way, and the OP-1 needed a restart again. Side B is still the tone. So it's something about writing this side: most likely that a side can't grow past what the OP-1 holds for it (352,844 bytes now), since every side write that worked was the same size or shorter. Not yet shown.

**Side B is back, by writing a shorter side (log `fieldcheck-2026-11-16T041944Z.txt`).** The owner recorded about 28 s onto side B on the OP-1 (4,949,548 bytes). FieldCheck copied that recording off into the level 2 folder as `side_b replaced 2026-11-16T042001Z.wav` and verified it, deleted side B, and sent the 3,992,876-byte copy: SendObjectInfo answered in 3 ms, SendObject in 825 ms, and side B read back byte for byte. So a side written shorter than the one it replaces works right after a reconnect, as the tone did in level 2, and every write that hung was one where the side grew. That's strong support for "a side can't grow over MTP" on 1.7.3, though growth from an empty side hasn't been tried.

## A hang in level 2, away from the album (FieldCheck, iPad, 2026-11-16)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-16T042721Z.txt`, level 2 report `fieldcheck-2026-11-16T042735Z`.

**Level 2 stopped at `write.preset-converted`** with "The OP-1 disconnected during this check": no answer for 30 s, nor to a ping, and the run took 45.8 s. The album check comes last, so it didn't run, and side B wasn't touched. There's no trace: level 2 doesn't trace its requests yet.

**Where it stopped, from free space.** After the reconnect, free space was 10,238,976 bytes below the start. The scratch tapes (5,645,976) and both presets as the OP-1 stores them (3,532,220 and 1,059,548) make 10,237,744, within 1,232 bytes. So both presets were written and are still there, and the drum preset's copy never reached the run folder. The hang was after the second preset was written: reading it back, reading free space, or reading the drum preset to copy it before deleting it. All of those are reads.

**What it changes.** It's the fourth hang today, and the first that isn't a side growing. Every earlier level 2 passed this check, including today's first, and the warm-up wrote and deleted the drum preset without trouble. So "a side can't grow" still fits the three side hangs, but the OP-1 can also stop answering elsewhere, and it may be getting more likely after several restarts in one day. Whether it was the same hang can't be told without a trace.

## Not growth: a side written over MTP can't be replaced after a reconnect (FieldCheck, iPad, 2026-11-16)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-16T043311Z.txt`, level 2 `fieldcheck-2026-11-16T043329Z` and level 3 `fieldcheck-2026-11-16T043349Z`. FieldCheck's leftovers from the hung run were deleted first, without trouble.

**Level 2 passed 10 of 10**, with the tone exactly as long as side B, 3,992,876 bytes. **Level 3's tape checks passed 6 of 6.** Then putting side B back, at the same length, hung exactly as before: side B's `DeleteObject` answered OK in 2 ms, and the `SendObjectInfo` after it got no answer in 30 s, nor a ping in 5 s. The OP-1 froze and had to be restarted. So **the side didn't grow, and it still hung: the growth rule is wrong.**

**What fits all four side hangs, and all three side writes that worked:**

| Write | Side B held | Result |
|---|---|---|
| Probe, 2026-11-08 | audio, the same bytes | worked |
| Level 2, twice today | the owner's audio | worked |
| Put-back after the owner recorded over side B | a recording made on the OP-1 | worked |
| Level 3, and both put-backs, after a reconnect or restart | FieldCheck's tone, written over MTP in an earlier connection | **hung**, every time |

So the likely rule is: **once the OP-1 leaves MTP mode, a side written over MTP can't be written over MTP again**, at any length, until it's recorded over on the OP-1. A restart doesn't clear it: two of the hangs came right after one. Recording over the side on the OP-1 does. Not yet known: whether writing a side twice in one connection works, and whether anything visible, such as the side's ObjectInfo, tells the two kinds of side apart. A side's ObjectInfo is 142 bytes in both states.

**Decided by the owner: album writing is off on 1.7.3, as a future improvement** (ADR 0002's change log). The owner's app needs only to read and copy the album. Side B is left holding FieldCheck's 22.6-second tone for now. The verified copy is in `level2-2026-11-16T043329Z`, and putting it back means recording over side B on the OP-1 first, then FieldCheck's put-back.

## The OP-1 crashed on a side header read, right after connecting (FieldCheck, iPad, 2026-11-16)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-16T130232Z.txt`, level 1 report `fieldcheck-2026-11-16T130249Z`.

**The owner recorded about 13.8 s onto side B on the OP-1, then entered MTP mode.** As it connected, FieldCheck's own check for a side to put back started reading: the album listing, then each side's 44-byte header with GetPartialObject. That check never finished. Level 1 started about 5 s later, and its first request queued behind it. **The GetPartialObject got no answer in 30 s, nor a ping in 5 s, and the OP-1 showed a crash stack on its screen.** It's the first crash, not just a hang. After a restart, the same check read side B, 2,435,116 bytes, without trouble.

**What it suggests, not shown:** reading a side right after recording it, as the OP-1 enters MTP mode, may catch the OP-1 while it's still finishing the album. Every hang today but one involved an album side.

**What changed in FieldCheck:** it no longer reads the album when an OP-1 connects, since album writing is off and the put-back offer was the only reason. It traces every MTP request from the moment an OP-1 connects, so a hang in its own checks names its request too. Before, only requests during a level or the cleanup were traced, so this one showed only as the `✕` line.

## Level 1 matches the baseline; level 2 hangs reading back a write (FieldCheck, iPad, 2026-11-16)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-16T131147Z.txt`, with every MTP request traced from connect.

**Level 1 passed 18 of 18, twice, with 0 changed** against the built-in 1.7.3 baseline, so step 22's comparison finds no false change on hardware.

**Level 2 hung twice, each time on a GetObject reading back a file it had just written.** **The OP-1 wasn't stuck either time,** the owner says: unplugging and plugging it back in, with no restart, was enough, and the next connection worked at once.
- First run, in `names.maximum`: the 13-character tape's tracks were being written. `SendObject` of 705,644 bytes answered OK in 166 ms, then `GetObject 0x8F`, the read-back, got no answer in 30 s, nor a ping.
- Second run, in `write.preset-converted`: `GetObject 0xF0`, the drum preset just written, got no answer, the same way.

Neither involves the album. Both checks passed in every level 2 on 2026-11-15 and in two of today's. **Since the OP-1 was fine, the request was most likely lost or stuck on the iPad's side, in ImageCaptureCore,** which sends one request at a time: the ping queued behind the stuck GetObject, so it can't tell a lost reply from a dead OP-1. FieldTapeKit's session now logs when an abandoned request's answer arrives late, and how late, to tell slow from lost. Not yet known: which of today's earlier "stuck" hangs were the iPad's, since the OP-1 was restarted each time without checking whether a replug alone would do.

## Levels 1 and 2 match the baseline; level 3 hangs on a read (FieldCheck, iPad, 2026-11-16)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-16T132015Z.txt`.

**Level 1 passed 18 of 18 and level 2 9 of 9, with 0 changed** against the built-in baseline, and 2 not run as expected: the long check, and the album, with album writing off. Level 3 ran after a reconnect, passed `reconnect.handles`, `names.maximum` and `reconnect.renamed`, then hung in `reconnect.kept`: `GetObject 0x1D4`, the scratch tape's `track_4.wav`, got no answer in 30 s, nor a ping. **The OP-1 wasn't stuck.** It's the third hang in a row on a GetObject of a small file, after its listing answered in about 1 ms.

The late-answer trace added after the last run didn't show whether an answer came later: it was kept in the trace, but logged only with a failure. FieldCheck now logs a late answer as soon as it arrives.

## The hang is a 60-second stall, and FieldTapeKit gives up on the session too soon (FieldCheck, iPad, 2026-11-16)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-16T132641Z.txt`.

**Level 1 stopped in `read.cost`**, on its one 16 MiB GetPartialObject, which takes 0.89 s normally. It got no answer in 30 s, nor the ping in 5 s. The owner left the OP-1 connected for a minute: **the read answered after 60.5 s**, and was dropped. The OP-1 wasn't stuck. So today's hangs are most likely **stalls of about 60 s that end on their own**: the same as the probe's one GetPartialObject that "hung for 60 seconds and never recurred" (ADR 0002's table of findings), now recurring. The ping can't help: ImageCaptureCore sends one request at a time, so the ping waits behind the stalled request.

**And FieldTapeKit made it worse.** Once the ping failed, the session marked itself disconnected for good, though the OP-1 was still there. A second level 1, after the read had answered, failed at once ("took 0.0 s"), as did the cleanup and level 2's plan, until the OP-1 was replugged. So every stall today cost a replug, and the earlier ones a restart, when waiting about a minute might have been enough.

Not yet known: what causes the stall, why it's frequent today and rare before, whether the data of a request that answers late is right, and whether 60 s is a limit somewhere, such as in ImageCaptureCore or the OP-1's USB stack.

**Decided by the owner:** FieldTapeKit now notes a request as slow after 30 s and waits for it until 90 s, with no ping (ADR 0002's change log). A stall that ends within that is just a slow request, and its answer is checked as usual.

## A stalled request ends after about 60 s with nothing, and the next one stalls too (FieldCheck, iPad, 2026-11-16)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-16T133647Z.txt`, with FieldTapeKit waiting up to 90 s.

**Level 1 passed 17 of 18.** In `read.cost`, the 1 MiB GetPartialObject at offset 0xA00000 stalled. FieldTapeKit noted it slow after 30 s and kept waiting. At about 60 s, the request came back, **but with no response container**: FieldTapeKit reported it as an unreadable response. So a stall doesn't end with the OP-1's answer. Most likely ImageCaptureCore gives up on the request itself after about 60 s, and the earlier "answered after 60.5 s" was the same empty give-up, not data.

**Then the next request stalled too.** Level 2's plan, a GetObjectHandles, got no answer for 30 s, with nothing on FieldCheck's screen to say it was waiting, so its button seemed to do nothing. So after one stall the connection stays stuck until a replug. The OP-1 itself seems fine each time.

**What it suggests:** the stuck part is on the iPad's side, in ImageCaptureCore or its background service. The OP-1 was restarted several times today and the stalls kept coming back. The iPad hasn't been restarted. That's the next thing to try.

## The control: FieldCheck from before the album work stalls too (FieldCheck at 21450d5, iPad, 2026-11-16)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-16T135303Z.txt`.

To tell our changes from the OP-1's state, FieldCheck was built from commit `21450d5` (step 18), from before any album work, with the old 30 s timeout and ping. It's the build that passed every level on 2026-11-15. The iPad had been restarted. **Level 1 stalled in `read.cost` the same way**: "The OP-1 disconnected during this check" after 54.5 s, and level 2 couldn't start. So **the stall isn't caused by anything changed since step 18.** It's in the OP-1's state, the iPad, or the cable, and it began right after side B was written over MTP several times, late on 2026-11-15.

## The Mac copies every tape cleanly, with the same cable (the owner, macOS companion app, 2026-11-16)

Right after the control stalled on the iPad, the owner plugged the OP-1 into the Mac with the same cable and copied all three tapes off with the macOS companion app: 2026-286#01, 2026-220#01 and 2026-276#01, about 100 MB in all. **None stalled.** 2026-276#01's four tracks have the SHA-256s FieldCheck recorded for it on the iPad (`d47bbe1d…`, `46d0b9be…`, `4daf143e…`, `714da5ed…`), so the OP-1 served them exactly.

So the OP-1 and the cable work. **The stall is on the iPad's side:** its USB port, iPadOS's MTP service, or ImageCaptureCore on it. Restarting the iPad didn't clear it. Not yet tried: another iOS device, such as the iPhone the probe also ran on (2026-11-08).

## The iPhone passes all three levels: the stall is this iPad's (FieldCheck, iPhone, iOS 27.2, 2026-11-16)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-16T140744Z.txt`, the same FieldCheck build, OP-1 and cable as the iPad's last runs.

**Every level passed, with 0 changed against the baseline:** level 1 18 of 18, level 2 9 of 9 (the long check and the album not run, as expected), and level 3 6 of 6, in 1.3 s. No request was slow. It's the first clean run of all three levels since 2026-11-15.

So **the stall belongs to this iPad**, iPad Pro on iPadOS 27.2.1: its USB-C port, or a state its MTP stack has kept since the evening of 2026-11-15, which a restart didn't clear. The OP-1, the cable, FieldTapeKit and FieldCheck all work. Not yet known: what on the iPad causes it, and whether it clears by itself.

## The second read before a delete passes on the OP-1 (FieldCheck, iPhone, iOS 27.2, 2026-11-17)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-17T032616Z.txt`, FieldCheck built from `2905747` (step 23). Since step 23, any delete covered by a copy first reads the OP-1 again and matches it to the copy. A mismatch throws before anything is deleted, so each pass means the second read agreed.

- **The writing conformance passed 6 of 6.** `moveTape` moved a duplicate of 2026-286#01 (3,036,280 bytes) off in 3.2 s. The restore with `.replace(archivingExistingTo:)` archived the scratch tape and restored over it in 3.6 s. Every track's SHA-256 is the one from earlier runs.
- **Level 2 passed 9 of 9, with 0 changed,** in 10.4 s. The long check and the album didn't run, as expected. Its track replace and drum preset removal go through `keepingCopyAt:`. The kept `track_1.wav` has the SHA-256 `write.exact` recorded for it (`0b22dc9e…`). The kept drum preset is the 3,532,220 bytes the OP-1 stored.
- **Level 3 passed 6 of 6, with 0 changed,** after a reconnect.
- **No request was slow,** so the second read cost no visible time at these sizes.

The log doesn't list each request, so it can't show the second GetObject itself. What the passes show is that the second read agrees with the copy on real hardware, with no false mismatch. A real mismatch is tested only in the simulator.

## The Mac stalls the way the iPad does (FieldCheck, Mac, macOS 27.0.1, 2026-11-17)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-17T125328Z.txt`, the first FieldTapeKit run on a Mac (step 24a, unsandboxed). ImageCaptureCore found the OP-1 and opened a session with no authorization request.

- **Level 1 passed 17 of 18,** with every pass matching the baseline. 1 MiB chunks cost about 59 ms more per MiB of offset, as on iOS.
- **`read.cost` failed on its one 16 MiB GetPartialObject,** the request the iPad stalled on (2026-11-16):
  - It was noted slow at 30 s.
  - At about 60 s, ImageCaptureCore called back with no error and no response container, so FieldTapeKit reported an unreadable response.
- **The next request stalled the same way.** Level 2's planning sent GetObjectHandles, which came back empty after about 60 s, so level 2 didn't start. Nothing was written.
- **A replug cleared it.**

So **the stall isn't only the iPad's.** Two hosts show it: the iPad and this Mac. The iPhone 17 Pro, also USB-C, has passed every run with the same OP-1 and cable.

The empty answer at about 60 s, with no error, looks like ImageCaptureCore giving up on the request. On the Mac, the companion app, FieldKit (Teenage Engineering's Mac app, confirmed by the owner), copied 100 MB cleanly with the same cable (2026-11-16). That copy didn't go through ImageCaptureCore. FieldKit bundles and links `libmtp` and `libusb`, and IOKit, not ImageCaptureCore (`otool -L`, 2026-11-17).

So the OP-1, the cable and the Mac's USB port carry 100 MB without a stall. That points the stall at ImageCaptureCore, on the Mac and the iPad, or at the requests we send through it. libmtp's requests may differ from ours, such as in how much each read asks for, so that isn't proven.

FieldCheck wrote a draft ADR calling `read.cost` incompatible. Its rule of no draft ADR for a check the OP-1 stopped answering during (2026-11-16) doesn't catch a stall that ends in an empty answer, so the draft is wrong and isn't kept.

### The second Mac run: whole-file copies work, chunked reads stall (2026-11-17)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-17T130419Z.txt`, after a replug. The conformance suite ran first, then level 1.

- **The conformance suite passed 19 of 19** in 10 s.
  - `copyTape` copied 2026-276#01, 78 MB, in 4.3 s, and every track has the SHA-256 recorded on the iPad.
  - `side_a.wav` (`65c9af35…`) and `tapes/2026-220#01/track_4.wav` (`9aecf102…`) have the SHA-256s of every earlier run. `shasum` on the Mac's copies agrees.
  - So **FieldTapeKit's copy path, one GetObject per file, works on the Mac:** about 120 MB with no stall.
- **Level 1 stalled in `read.speed`.** It was on a 1 MiB GetPartialObject at offset 8 MiB, the 9th chunk of the 22 MB track, not on a 16 MiB read.
  - The request came back empty after about 60 s.
  - The next two requests, each a 1 MiB read at offset 0, came back empty after about 60 s too.
  - So `read.partial`, `read.speed` and `read.cost` failed, and level 1 took 184 s.

What the stalls on the iPad and the Mac have in common, so far:
- **Where they hit:** in a run of back-to-back GetPartialObject chunks of a large file. That was at offset 8 MiB here, on the 16 MiB read in the first Mac run, and at 0xA00000 on the iPad. The point varies, so **the size of the read isn't the cause.**
- **After a stall,** every request comes back empty after about 60 s until a replug, even a small read at offset 0.
- **Chunked reads are costly for the OP-1:** a chunk takes about 59 ms longer per MiB of offset, as if the OP-1 reads from the file's start each time. Whether that load is what trips the stall isn't known.
- **Whole-file GetObject:** on the Mac, it hasn't stalled yet. On the iPad, GetObject reads did stall (2026-11-16), so it isn't immune.

FieldCheck wrote a second wrong draft ADR, calling three reads incompatible. It isn't kept.

### Image Capture doesn't keep FieldCheck out (2026-11-17)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-17T131359Z.txt`, and a screenshot in `probe-results/mac-image-capture-2026-11-17/`. Image Capture was open with the OP-1 selected, showing "0 items", since it lists only photos and videos. FieldCheck was launched after it, and **connected in 0.17 s and read the device info and storage.** No `couldNotOpen`.

So on macOS, ImageCaptureCore lets two apps hold the OP-1 at once, and ADR 0002's guess that Image Capture would cause `deviceInUse` is wrong. That has two consequences:
- **Another app can send requests to the OP-1 between ours.** FieldTapeKit's safety rules assume it's the only one changing the OP-1, and nothing tells it when another app is there.
- **Still to try as the cause of `deviceInUse`:** FieldKit, which reaches the OP-1 through libusb, not ImageCaptureCore, so it may claim the USB interface for itself.

Not yet run: any FieldCheck check while Image Capture holds the OP-1.

### FieldKit holds the OP-1 so that ImageCaptureCore never sees it (2026-11-17)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-17T131642Z.txt`. FieldKit was open and showing the OP-1's files, and the OP-1 said MTP connected. FieldCheck logged nothing after "Watching", with no `couldNotOpen`.

While FieldKit showed the files:
- **`ioreg` listed the OP-1 as product 0x0102,** MTP mode, with `UsbExclusiveOwner` set to FieldKit's process (`field kit`).
- **`tools/op1-icc-list.swift` browsed for 10 s** and found only the owner's iPad. ImageCaptureCore didn't report the OP-1 at all.

When the OP-1 was in its normal mode (0x8102), FieldKit kept a user client open on it, beside MIDIServer and usbaudiod.

So **another app holding the OP-1 can't reach FieldTapeKit through ImageCaptureCore.** The OP-1 just never appears. Image Capture shares it, and FieldKit hides it. Detecting FieldKit would take macOS-only IOKit code that finds an 0x0102 device with another exclusive owner, and `UsbExclusiveOwner` isn't a documented property.

## FieldCabinet's moves and restores stall reading a tape's track 4 (FieldCabinet, iPad, iPadOS 27, 2026-11-18)

FieldCabinet, the owner's app, reported that moving the OP-1's active tape, or its last tape, to its cabinet stalls on an iPad. Copying any tape, and moving other tapes, worked. It calls `copyTape`, then `deleteTape(_:keeping: .archive)`. The first run with FieldTapeKit's request log (`com.jnjosh.FieldTapeKit`, category `mtp`) caught it. Excerpt in `probe-results/fieldcabinet-move-2026-11-18/console-excerpt.txt`, firmware 1.7.3.

- **`copyTape` worked.** It read the active tape's four tracks, 21, 18, 18 and 21 MB, with one GetObject each in about 1 s apiece, and `tape.json`. The archive is in the cabinet.
- **`deleteTape(_:keeping:)` stalled on its second read,** before any delete. Tracks 1 to 3 read back in about 1 s each. Track 4's GetObject got no answer: noted slow at 30 s, then an empty answer from ImageCaptureCore 61 s after it was sent. So the call threw, no DeleteObject was sent, and FieldCabinet said the tape was still on the OP-1, with its archive kept.
- **Then the device reset itself.** The next request, a GetObjectHandles, came back empty after 14 s. ImageCaptureCore then removed the device and found it again 2 s later, with new handles, and every request answered normally. Whether the owner unplugged anything isn't recorded. Earlier stalls on the iPad and the Mac needed a replug.

The first run looked like the stall seen on the iPad and the Mac (2026-11-16 and 2026-11-17): a run of large back-to-back reads, here the 8th whole-track GetObject in a row. **The second run disproved that.**

**The second run (08:26), with one tape left on the OP-1, so it's the active one.** The owner reports that moving it fails every time, in `copyTape`, and that the OP-1 itself never freezes.
- `tape.json` and tracks 1 to 3, all blank (44 bytes), read in 1 to 17 ms.
- **Track 4, the first large read of the run, stalled:** noted slow at 30 s, an empty answer at 61 s, then the next request empty after 5 s.
- Then the device was removed and found again 2 s later, as in the first run.

**What both runs share:** the same file, track 4 of the OP-1's active tape. In the first run it read once and stalled on the second read. In the second it stalls on the first. Every other tape's tracks read fine in both runs. So it's about that file, or the active tape, and not the number of reads before it. The owner's idea that the OP-1 must keep one tape isn't shown, since nothing was deleted.

**Not known yet:**
- **The iPad or the OP-1?** Whether the iPhone, which hasn't stalled yet, reads that track.
- **The active tape?** Whether the same tape copies once another tape is active.
- **Its size:** track 4's length. The log doesn't show object sizes.

The safety rules held in both runs: nothing changed on the OP-1, and the error came back in about 75 s.

**The third run (08:30), restoring a tape from the cabinet as a new tape.**
- **What worked:** FieldTapeKit made the tape's folder, then sent tracks 1 to 3 (21, 18 and 18 MB, 2.5 to 2.9 s each) and read each back (about 1 s).
- **Track 4 stalled:** it sent fine (21,172,100 bytes, 2.9 s), but its read-back GetObject got an empty answer at 60 s.
- **FieldTapeKit kept going on a connection that no longer answered.** It tried to delete the unverified track 4, which came back empty after 60 s. Then the cleanup's listing came back empty after 60 s, and so on, a minute per request. The pasted log ends mid-wait.
- **What's probably left on the OP-1:** a half-made tape with its folder and four tracks, but no `tape.json`, which a restore writes last, and with track 4 unverified. The tape is still in the cabinet.

**What all three runs share:** every stall is a whole-file GetObject of a tape's track 4. Twice it's the same size, 21,172,100 bytes: the first run's second read, and this read-back. The first run read it once fine. Track 1, at 21,168,044 bytes, never stalled. So it may be this recording's track 4 itself, its size or its contents, more than the active tape or the number of reads. The second run's track 4 size isn't in its log.

**A FieldTapeKit problem this shows:** after an empty answer, the session stays open. Every later request then waits about 60 s, and cleanup deletes are sent on a connection that doesn't answer. An empty answer to DeleteObject doesn't even say whether the delete happened.

**What the OP-1 did with the half-made tape:** the owner left MTP mode, and the OP-1 reset by itself, without freezing. It wrote a `tape.json` with default values for the tape, which had four tracks but no `tape.json`. The tape plays, but the archived loop positions are lost, as expected with the archive's `tape.json` never written. So a tape folder without `tape.json` isn't fatal to the OP-1: it makes a default one once it leaves MTP mode. Whether it also rebuilds the clips from the tracks wasn't recorded. Restoring the archive again over this tape would put the loop back, once track 4 reads back.

**Still to find out:**
- Whether that track 4 stalls when it's read on its own, on a fresh connection.
- Whether the iPhone reads it.
- The second run's track 4 size.

## The stall isn't about one file: the same read works twice, then stalls (FieldCheck, iPad, iPadOS 27.2.1, 2026-11-25)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-25T173619Z.txt`. The owner copied `tapes/2026-220#01/track_4.wav` (22,056,500 bytes) three times from Explore, on one connection. It's the stall plan's step 1 on a different track from the planned one, without the replugs between tries.

- **Copies 1 and 2 worked.** They are identical, SHA-256 `9aecf102…`, the same as every earlier run and as the 2026-11-18 archive. The second read took 1.1 s.
- **Copy 3 stalled on the same request,** GetObject `0x32`, sent about 2 s after copy 2 finished. The listing just before it answered in 1 to 2 ms per request. It was noted slow at 30 s.
- **It ended after about 54 s, not 60,** with an empty answer, and "Disconnected" 0.1 s later. Every earlier empty answer timed came at about 60 s. Whether the owner unplugged then, or the device went away by itself, isn't known.

**The cabinet's archives, copied to the Mac, are intact.** Every file in all four matches its `reel.json` by SHA-256: 2026-220#01, 2026-276#01 twice, and 2026-286#01.

**They also correct the 2026-11-18 reading, that the stall may be about one recording:**
- 2026-276#01's track 4 (21,172,100 bytes, `714da5ed…`) was read whole for the archive made at 08:19:30, stalled at 08:19:33, and was read whole again for the archive made at 08:25:31.
- The second run's `tape.json` (323 bytes), blank tracks and archive match 2026-220#01, so the track that stalled was most likely today's. It was read whole for the archive made at 08:23:55, then stalled at 08:26:55.
- The 2026-11-16 logs have stalls that aren't a large read at all: a SendObjectInfo of 78 bytes, and the read-back of a 705,644-byte track. "Every stall is a track 4" holds only for the three FieldCabinet runs.

**What it rules out:** a particular file's contents or size, since the same request works and then stalls. Neither does it take a lot of traffic first: one stall on 2026-11-16 (`…130232Z`) was the second request traced, and the second FieldCabinet run stalled on its first large read.

**Still open:** the host, ImageCaptureCore's own traffic, and the raw passthrough. The active tape wasn't tested on purpose. The iPhone hasn't stalled, but it has only two full runs, and today's rate was one read in three, so it needs many repeats before it counts as clear.

## The iPhone stalls too, on its first large read (FieldCheck, iPhone, iOS 27.2, 2026-11-25)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-25T174257Z.txt`, minutes after the iPad's run, with the same OP-1 and the same file, `tapes/2026-220#01/track_4.wav`.

- **The first copy stalled,** about 20 s after connecting: sent at about 28.3 s, noted slow at 30 s, and an empty answer 59.6 s after it was sent.
- **The owner touched nothing for about 2 minutes.** FieldCheck still said connected, with no "Disconnected" in the log. The OP-1 said connected and wasn't frozen.
- **The connection hadn't recovered.** A second copy got no further than its listing: a GetObjectHandles, sent at about 199.7 s, came back empty after 58.6 s.

**So no host is immune:** the iPad, the Mac and the iPhone have all stalled. The iPhone's earlier clean record was thin. Of its two FieldCheck runs, only 2026-11-16's read the 22 MB track. FieldTapeKit's session code has changed only in its logging since the iPhone's last clean run.

**A stall doesn't clear by waiting,** at least for 2 minutes, and the OP-1 isn't always removed and found again by itself, as it was in the first two FieldCabinet runs.

**What the runs share:** this OP-1, perhaps the cable (not recorded for today), and FieldTapeKit through ImageCaptureCore. FieldKit's clean 100 MB on the Mac (2026-11-16) is the only result that points away from the OP-1 and the cable, and it's one session. FieldKit copying the same track at least 10 times is the next test.

## FieldKit copies the same track ten times without a stall (the owner, FieldKit on the Mac, macOS 27.2.1, 2026-11-25)

About 3 minutes after the iPhone's stall, the owner copied `tapes/2026-220#01/track_4.wav` ten times in FieldKit, which uses libmtp and libusb rather than ImageCaptureCore.

- **All ten are right:** 22,056,500 bytes each, SHA-256 `9aecf102…`, the same as every earlier copy. None stalled.
- **They were made 4 to 5 s apart,** from 12:50:34 to 12:51:15, by the date each was added to Downloads. All ten show the same modification date, 2026-11-18 08:24:38, so those dates say nothing about when they were copied.
- **Most likely ten separate reads, but not proven.** Each is its own file, and they take up different amounts of disk, so they aren't clones of one file. FieldKit does have a preview cache, and nothing recorded its USB traffic.
- **Not recorded:** the cable, though the owner doesn't think it's the cause, and whether all ten were on one connection.

**Against FieldTapeKit's 2 stalls in 4 reads of the same track today,** ten clean reads in a row would be about 1 chance in 1,000 if FieldKit stalled as often. That rate comes from only four reads, on two hosts, and FieldTapeKit hasn't run on this Mac today. It still makes the OP-1 or the cable alone (H9) unlikely, and points to ImageCaptureCore, or to how FieldTapeKit uses it (H7, H8).

## The repeated read stalls on the 4th read, with and without a pause (FieldCheck, iPad, iPadOS 27.2.1, 2026-11-25)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-25T180124Z.txt`, two runs of `tapes/2026-220#01/track_4.wav`, each on its own connection.

| Run | Reads that worked | The stall |
| --- | --- | --- |
| No pause | 3, about 1.16 s each | Read 4's GetObject, empty after 60.7 s |
| 10 s pause | 3, about 1.16 s each | Read 4's GetObject, empty after 61.1 s |

- **Both stalled on read 4,** about 3 s after the first read began without a pause, and about 35 s after with one. So a 10 s pause didn't help, and it isn't time since the first read. Two runs can't show that read 4 is a pattern: the iPad's earlier run today stalled on its third copy.
- **ImageCaptureCore reported nothing during either stall.** The only `·` lines are the catalog's, 0 media files and 0 items, at each connect. No PTP event, item or error. It can still be busy without saying so.
- **Nothing came back:** 0 bytes of response and 0 of data. That's all ImageCaptureCore passed on, so it doesn't show whether the OP-1 sent any of the file.
- **Read 4's listing answered in 0 to 5 ms per request, right before the stall.** In each trace, the only request that didn't answer is the GetObject.
- **Not total bytes:** the stalls came after 66 MB here twice, after 44 MB on the iPad earlier today, after none in this connection's log on the iPhone, and after 135 MB in the first FieldCabinet run.
- **Not known:** whether the number of requests since connecting matters, since the log keeps only the last 50.
- **The owner ended both connections,** at 149 s and 275 s, by unplugging after each failure had been reported. So neither stall made the OP-1 disconnect in the 27 s and 9 s before that.

**Today's count through FieldTapeKit:** 12 reads of this track, 8 worked and 4 stalled. At that rate, FieldKit's ten clean copies would be about a 1 in 60 chance, not the 1 in 1,000 worked out from 4 reads above.

**A difference not tested yet:** FieldTapeKit lists folders before every read, 15 small requests here. FieldKit's requests haven't been recorded.

## The iPhone's repeated read stalls on read 1, then on read 6 (FieldCheck, iPhone, iOS 27.2, 2026-11-25)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-25T180722Z.txt`, the same two runs as the iPad, each on its own connection.

| Run | Reads that worked | The stall |
| --- | --- | --- |
| No pause | 0 | Read 1's GetObject, empty after 61.1 s |
| 10 s pause | 5, about 1.18 s each | Read 6's GetObject, empty after 61.2 s |

- **No fixed read number:** 4 and 4 on the iPad, 1 and 6 here, and 3 and 1 in the earlier copies. The iPad's matching 4s look like chance.
- **No sign that a pause helps:** 5 reads against 0 here, but 3 against 3 on the iPad. One run of each on each host.
- **The same otherwise as the iPad:** nothing reported by ImageCaptureCore during the stall, 0 bytes of response and 0 of data, and the listing just before it answered in about 1 to 17 ms per request.
- **Only a big read stalled first.** In the traces, the listings around it and the one small GetObject, 510 bytes, answered. 2026-11-16's stalls on small requests haven't been seen today, except after a stall.
- **Both disconnects were the owner,** 181 s and 400 s after the failure was reported. Nothing was sent in between, so it isn't known whether the connection recovered, but ImageCaptureCore didn't drop it.

**Today's count through FieldTapeKit:** 19 reads of this track, 13 worked and 6 stalled. At that rate, FieldKit's ten clean copies would be about a 1 in 44 chance.

## What a stall is: the OP-1's data stops partway through a USB transfer (FieldCheck, Mac, macOS 27.2.1, 2026-11-25)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-25T190901Z.txt`, and the Mac's system log around it in `probe-results/mac-stall-2026-11-25/log-excerpt.txt`. Repeated read of `tapes/2026-220#01/track_4.wav`, no pause: read 1 worked in 1.1 s, read 2 stalled.

At the end of the stall, in the same millisecond:
- **ImageCaptureCore's `ptpcamerad`:** `HostUSB ! readBulkData: (timedout) 0x100000:0xe0004051`.
- **The USB kernel driver:** `device 1 (OP-1@00100000) endpoint 0x89: status 0xe00002d6 (timeout): 901120 bytes transferred`.

So:
- **The GetObject was accepted and data was moving.** The host's bulk read had 901,120 bytes, 880 KiB or 55 × 16 KiB, when no more came.
- **The 60 s is the host's limit** on that read, and FieldTapeKit's empty answer is `ptpcamerad` giving up. It passed on none of the 901,120 bytes.
- **Where in the file isn't known.** The log doesn't say how many transfers came before the one that timed out.
- **`ptpcamerad` logged nothing else** from the request to the timeout, and nothing after it until the device went away. So there's no sign of traffic of its own (H7), nor of it clearing the endpoint or cancelling the transfer after the timeout. That fits every later request stalling until a replug, though the log can't prove it.
- **It doesn't say whose fault it is.** The host was waiting for data that didn't come. The OP-1 may have stopped sending, or the host's controller may have lost track. Three hosts show it, which makes one host's hardware unlikely.

**How FieldKit differs, from its bundled `libmtp` (disassembled, arm64):** its read loop asks for at most 16 KiB per `libusb_bulk_transfer`, one after another. ImageCaptureCore's read was for at least 901,120 bytes in one. So there's a gap between FieldKit's requests every 16 KiB, and none in ours. **That the size of the host's transfer is what trips the OP-1 is a hypothesis, H10, not shown.** An app can't set ImageCaptureCore's transfer size. 1 MiB GetPartialObjects have stalled too; smaller ones have only been tried a few at a time (2026-11-08), without a stall.

**Also seen:**
- The stall's 61.1 s is 1.1 s over the host's 60 s. The five stalls timed to the millisecond are 60.7 to 61.2 s. A whole read takes 1.1 s, so the transfer that timed out may have begun late in the file. It may also be slack in the timer.
- The OP-1 was first attached as "OP-1 Disk", a mass storage device with the same USB IDs as MTP mode (`2367:0102`), then in normal mode (`8102`), then MTP mode. `device.identity` also needs the device to be a camera, so FieldTapeKit can't take it for an OP-1 in MTP mode.
- The disconnect at 141 s, 47 s after the failure, was followed 0.2 s later by the OP-1 in normal mode. That looks like leaving MTP mode.
- PTP event 0x4006 for the battery came 12 s before the stall, and nothing during it.

**Today's count through FieldTapeKit:** 21 reads of this track, 14 worked and 7 stalled, one in three on all three hosts together. At that rate, FieldKit's ten clean copies would be about a 1 in 58 chance.

## Small pieces stall too, always on a 16 KiB boundary, and reopening the session doesn't help (FieldCheck, Mac, macOS 27.2.1, 2026-11-25)

Log `firmware/1.7.3/runs/fieldcheck-2026-11-25T191948Z.txt`, and the Mac's system log in `probe-results/mac-stall-2026-11-25/pieces-log-excerpt.txt`. The first 4 MiB of `tapes/2026-220#01/track_4.wav`, over and over, each size on its own connection.

| Pieces | Read before the stall | Received in the stalled USB transfer |
| --- | --- | --- |
| 1 MiB | 3 pieces, 3 MiB | 655,360 bytes, 40 × 16 KiB |
| 256 KiB | 24 passes and 10 pieces, 98.5 MiB | 98,304 bytes, 6 × 16 KiB |
| 64 KiB | 31 passes and 16 pieces, 125 MiB | 49,152 bytes, 3 × 16 KiB |
| Whole file, the earlier Mac run | 1 read, 21 MiB | 901,120 bytes, 55 × 16 KiB |

- **All four stalls stopped at an exact multiple of 16 KiB** of the stalled transfer. Two readings: the OP-1 sends 16 KiB at a time and didn't queue the next, or the Mac counts in its 16 KiB memory pages. The log can't tell them apart.
- **H10 isn't right down to 64 KiB:** host requests that small stall too. Pieces of 16 KiB or less, as in FieldKit's reads, weren't tried.
- **Whether smaller pieces stall less often isn't clear.** Today's whole-file reads stalled once per 42 MiB on average. The 256 and 64 KiB runs read 223.5 MiB with 2 stalls, where that rate would give about 5. Two or fewer would happen by chance about 1 time in 10.
- **Not a fix either way:** 64 KiB pieces took 11 s for the first 4 MiB, and each piece costs more further into the file, so a 22 MB track would take minutes.

**Reopening the session doesn't recover it, 3 of 3 (H11).** ImageCaptureCore closed and opened its session in about 20 ms. The next request's read got 0 bytes and timed out after 60 s, then was still waiting when the OP-1 left MTP mode. `ptpcamerad` logged no abort of the stuck pipe at the reopen, only when the device went away.

**What recovers it:** the owner reentered MTP mode on the OP-1, and the Mac then found it again with new handles, about 2 to 3 s after it left. The log shows the OP-1 going from MTP mode (`0102`) to normal (`8102`) and back. The OP-1 wasn't restarted, as far as the log shows.

**Where that leaves the cause:** the OP-1 stops answering on its data pipe, on three hosts, with reads from 64 KiB to a whole file, and stays that way until it leaves MTP mode. That fits a fault in its MTP code. It isn't proven: FieldKit's ten clean reads of the same file show the OP-1 can do it, and what ImageCaptureCore does differently, beyond the size of each USB read, isn't known.

## libmtp reads the track 100 times on the Mac without a stall (macOS 27.2.1, 2026-11-25)

`research/tools/op1-libmtp-reads.c` reads one file up to 100 times with Homebrew's libmtp 1.1.23, in one session. It only reads, keeps nothing, and stops at the first failure. It replaces running `mtp-getfile` in a loop, since each of those opens and closes its own session, and closing it may end MTP mode. libmtp's device table has the OP-1 Field (`2367:0102`), and its read loop has the same 16 KiB limit as FieldKit's. Build it with:

```bash
DEVELOPER_DIR=/Applications/Xcode-27.2.0.app/Contents/Developer xcrun clang -std=gnu17 -Wall -Wextra -O2 -I/opt/homebrew/opt/libmtp/include -L/opt/homebrew/opt/libmtp/lib -lmtp research/tools/op1-libmtp-reads.c -o research/tools/op1-libmtp-reads
```

**Run by the owner,** on `tapes/2026-220#01/track_4.wav`, logs in `probe-results/libmtp-reads-2026-11-25/`:

- **100 of 100 worked in one session,** 2.2 GB in about 2 minutes. Every read was 22,056,500 bytes, SHA-256 `9aecf102…` on the first and the same bytes on the rest. Each took 1.14 to 1.54 s, 1.23 s on average, close to ImageCaptureCore's 1.1 to 1.2 s.
- **By chance?** No: FieldTapeKit's whole-file reads stalled 7 times in 21. At that rate, 100 clean reads have a chance of about 10⁻¹⁸. Even at one stall per 20 reads, it's under 1%.
- **How libmtp reads,** from the one-read debug log: 512 bytes first, then 16,384 at a time, 1,346 times, then the last 3,136. Before each file it sends GetObjectPropsSupported and one GetObjectPropValue. It doesn't list folders again.
- **`ptpcamerad` wasn't involved:** the Mac's log has no lines from it, and no error on the OP-1's data pipe, endpoint 0x89.
- **Ending a libmtp session takes the OP-1 out of MTP mode.** libmtp sends CloseSession and resets the USB device, and the OP-1 came back in normal mode (`8102`) about 0.35 s later, all 3 times. That includes an earlier run of the tool, at 16:33:16, whose output wasn't kept.

**What it shows:** the OP-1, this Mac and its port can serve this file repeatedly without a stall. The cable isn't recorded for the run. So a stall needs something in how ImageCaptureCore, or FieldTapeKit through it, reads.

**What it doesn't show:** which difference matters. At least four do differ: the size of each host USB read (16 KiB against at least 901,120 bytes, or 64 KiB in pieces), how the host handles the transfers, the requests around each read, and the 512-byte first read. It doesn't clear the OP-1 either: a device that stops answering for good until it leaves MTP mode, when a host reads another way, can still be at fault. The ImageCaptureCore and libmtp runs weren't interleaved: the last ImageCaptureCore run was two hours earlier.

**Not tried:** GetPartialObjects whose whole data phase, with its 12-byte header, fits in 16 KiB. That's the one difference an app can copy on iOS, since it can't set ImageCaptureCore's transfer size.

**Built the same day, not run yet:** FieldCheck's repeated read can read the first 4 MiB in 16,000-byte pieces, 263 GetPartialObjects a pass. 16,000 bytes keeps each data phase under 16 KiB and off a multiple of 512, so it ends in a short packet. Expected, from the 64 KiB run's 0.17 s a piece: about 45 s a pass. At the earlier pieces runs' rate, about one stall in 75 MiB, 50 clean passes (200 MiB) would happen by chance about 7 times in 100, so a clean run points to the size without proving it. One stall shows the size isn't enough. On the Mac, the kernel's line for a stall gives the bytes in the stalled USB read, which shows whether ImageCaptureCore asked for only one piece.

## 16,000-byte pieces don't stall: 50 of 50 (FieldCheck, Mac, macOS 27.2.1, 2026-11-25)

The run is `firmware/1.7.3/runs/fieldcheck-2026-11-26T025236Z.txt` (its name is in UTC; it ran from 21:53 to 22:31 EST). `tapes/2026-220#01/track_4.wav`, the first 4 MiB in 16,000-byte pieces, 50 times with no pause, in one session:

- **50 of 50 passes worked,** each 4,194,304 bytes with the same SHA-256. That's 13,150 GetPartialObjects and 200 MiB with no stall.
- **Each pass took 44.9 to 45.3 s,** as expected: about 0.17 s a piece, or about 93 KB/s.
- **The Mac's system log is quiet:** ptpcamerad logged only the connection, at 21:52, and the kernel nothing about the OP-1's endpoints. Its only USB errors were the Studio Display's, at 22:10.

**What it shows:** the stall is most likely in host USB reads of more than 16 KiB (H10, narrowed). The 64 KiB pieces stalled once in 125 MiB, and these ran 200 MiB without one. At the earlier rate, about one stall in 75 MiB, a clean 200 MiB would happen by chance about 7 times in 100, so it points to the size without proving it.

**What it doesn't show:** that it holds on iOS, where the stalls happened most and where ImageCaptureCore may read differently. Or past 4 MiB into the file, where each piece costs more.

**Not a fix as it stands:** at this speed a 22 MB track takes at least 4 minutes, and about 20 minutes from the 64 and 256 KiB runs' cost further into the file.

## 16,000-byte pieces don't stall on the iPad either: 50 of 50 (FieldCheck, iPad, iPadOS 27.2.1, 2026-11-26)

The run is `firmware/1.7.3/runs/fieldcheck-2026-11-26T134447Z.txt`. It was the same test as the Mac's: `tapes/2026-220#01/track_4.wav`, the first 4 MiB in 16,000-byte pieces, 50 times with no pause, in one session. Auto-Lock was off and FieldCheck stayed in front.

- **50 of 50 passes worked,** each 4,194,304 bytes with SHA-256 `88323c17…28dc968ff`, the same as on the Mac. That's 13,150 GetPartialObjects and 200 MiB with no stall.
- **Each pass took 45.4 to 45.6 s,** about 0.17 s a piece, or about 92 KB/s. That's a little slower than the Mac's 44.9 to 45.3 s, and just as steady.
- **ImageCaptureCore reported nothing** after the catalog, which had 0 media files and 0 items at the connect.
- **The disconnect at 5,039 s** came 44 minutes after the run ended, with nothing sent in between. The log doesn't say why.
- **Failing fast (step 4) wasn't exercised,** since nothing stalled.

**What it shows:** the iPad, the host with the most stalls, behaves like the Mac. With larger reads on 2026-11-25 it stalled on the 3rd or 4th whole-file read in all three runs. So host USB reads of more than 16 KiB are the trigger on iOS too (H10). At the pieces runs' rate, about one stall in 75 MiB, the two clean runs together, 400 MiB, would happen by chance about 1 time in 200.

**What it doesn't show:** whether a piece costs more further into the file, past the first 4 MiB. The 64 and 256 KiB runs suggested it does. Nor whether a stall could come with no USB read over 16 KiB at all.

**Still not a fix:** at 92 KB/s a 22 MB track takes at least 4 minutes, against about 1.2 s for a whole-file read that doesn't stall.

## A piece costs more the further into the file it starts, in a straight line (FieldCheck, iPad, iPadOS 27.2.1, 2026-11-26)

The run is `firmware/1.7.3/runs/fieldcheck-2026-11-26T151503Z.txt`. It read `tapes/2026-220#01/track_4.wav` in 16,000-byte pieces on one connection: the first 4 MiB once, then the last 4 MiB, from offset 17,862,196, 3 times. Each line gives the mean time of the first 10 and last 10 pieces of the pass.

| Pass | Time | First 10 pieces | Last 10 pieces |
| --- | --- | --- | --- |
| First 4 MiB | 45.6 s | 56 ms | 283 ms |
| Last 4 MiB, 3 times | 303.3 to 303.5 s | 1,037 to 1,042 ms | 1,263 to 1,267 ms |

- **All 4 passes worked,** with no stall. The last 4 MiB had the same SHA-256 each time, `cc494390…f579b1c`. That makes 54 of 54 passes in 16,000-byte pieces on the Mac and the iPad.
- **A piece costs about 54 ms plus 55 ms for each MB before it.** A straight line through the four means, by offset, fits each one within 4 ms. The three passes of the end were within 0.2 s of each other.
- **55 ms per MB is about 18 MB/s, the speed of a whole-file read,** 22 MB in about 1.2 s. So for each GetPartialObject the OP-1 most likely reads its file from the start up to the offset. That's an inference from the timing, not seen directly.
- **About 54 ms per request is left.** Whether it's ImageCaptureCore, the OP-1 or USB isn't known.

**What it means:** reading a file in small pieces through GetPartialObject costs time that grows with the square of its size. A whole 22 MB track in 16,000-byte pieces would take 1,379 requests and about 15 minutes, against about 1.2 s for one GetObject. Larger pieces need fewer requests, but 64 KiB pieces stalled (2026-11-25). So small GetPartialObjects through ImageCaptureCore can't copy a tape fast enough. They do avoid the stall, as far as 54 passes show.

**The one reader known to be both fast and free of stalls** is libmtp's: one GetObject, read 16 KiB at a time from the host (2026-11-25). An app on iOS can't set ImageCaptureCore's transfer size, so that needs a different way to reach the USB device, such as ADR 0001's fallback, a USB driver.

## The USB driver prototype builds, but a personal team can't sign it (ADR 0004, 2026-11-26)

`research/OP1Driver/` is ADR 0004's prototype: a USBDriverKit driver and an iPad app that carries it. Its project is generated with XcodeGen from `research/OP1Driver/project.yml`. It asks only the first question so far: can a driver claim the OP-1 in MTP mode on the iPad?

**What it does:**
- **The driver matches the OP-1's USB device,** `0x2367:0x0102`, not an interface. So the system's composite driver doesn't publish the interfaces that iPadOS's camera stack would take.
- **It opens the device and sets its configuration without matching interfaces.** Then it opens the interface that has a bulk in and a bulk out pipe, and logs every interface's class and endpoints.
- **It sends one GetDeviceInfo, outside a session, and reads the answer 16 KiB at a time,** as libmtp does. That changes nothing on the OP-1.
- **The app shows how far the driver got,** through a user client, and decodes the DeviceInfo's manufacturer, model, version, serial and operations. Each launch writes `op1driver-<timestamp>.txt` to Documents.

- **Added the same day, for ADR 0004's second question: a read test.** The driver has a second user-client call that does one MTP transaction with no data-out phase, reading the bulk pipe 16 KiB at a time, with 5 s allowed for each read. With it, the app:
  - opens a session (and never closes it, since that may end MTP mode),
  - finds `tapes/2026-220#01/track_4.wav` by listing,
  - reads it whole with GetObject, up to 100 times, stopping at the first failure.
  - Each read is timed and checked by SHA-256 against the first, and the first against the copy recorded on 2026-11-08 (`9aecf102…ecb69497`).
  - It only reads.

**Built, not run.** With signing off, the driver and the app compile against the DriverKit 27.2 and iOS 27.2 SDKs. The app carries the driver in `SystemExtensions/OP1Driver.dext`.

**The run, once it signs:**
1. On the iPad, set Auto-Lock to Never.
2. Build and run `research/OP1Driver/OP1Driver.xcodeproj`, scheme OP1Driver, on the iPad from Xcode, with the iPad unlocked.
3. Turn on the driver in Settings › Apps › OP-1 Driver.
4. Plug the OP-1 into the iPad and enter MTP mode on the OP-1.
5. Go back to OP-1 Driver. If its status reaches "GetDeviceInfo answered", tap **Read track 4 100 times**, and keep it in front. At about 1.2 s a read, it takes a few minutes.
6. Share `op1driver-<timestamp>.txt` from its Documents. If the driver never starts, the iPad's log in the Mac's Console app, filtered by `OP1Driver`, shows why.
7. **To give the OP-1 back to FieldCheck,** turn the driver off in Settings, then leave MTP mode on the OP-1 and enter it again. While the driver is on, it takes the OP-1 whenever it's plugged in. Set Auto-Lock back.

**Signing fails: Xcode takes the team for a personal team.** With automatic signing, Xcode said that personal teams, including the owner's, "do not support the DriverKit USB Transport (development) and DriverKit (development) capabilities", nor DriverKit Communicates with Drivers. Personal teams are the free kind, and DriverKit's development entitlements need a paid one.

**But the owner has a paid account, and the team looks paid:** an iPhone Distribution certificate for `Q285243259`, valid to 2027-03-05, and team profiles that last a year and list 22 devices. A free team has neither. Xcode's own record, though, lists only one team, `Q285243259`, as "Joshua Johnson (Personal Team)", with `isFreeProvisioningTeam = 1`. Why isn't known: a stale record in Xcode, a lapsed or renewing membership, or an agreement waiting to be accepted on developer.apple.com.

**The cause: the membership had lapsed.** It didn't renew automatically, though a card was on file. The owner renewed it on 2026-11-26. A build tried right after still failed the same way, and Xcode still recorded a personal team, since developer.apple.com didn't show the renewal yet.

**It signs now (2026-11-27):** once the renewal went through, Xcode recorded the team as an Individual team, not a free one. Xcode's Signing & Capabilities pane then said the team "does not have a program membership that is eligible for this feature", but `xcodebuild -allowProvisioningUpdates` built and signed both targets. The driver has `com.apple.developer.driverkit` and `com.apple.developer.driverkit.transport.usb` for vendor 9063, and the app has `com.apple.developer.driverkit.communicates-with-drivers`, all with team `Q285243259`. Both profiles list the iPad Pro (`00008132-001448DA2199001C`). **Xcode's own Run kept failing with the "not eligible" error until Xcode was restarted,** so the running app still held the account as it was before the renewal.

**On the iPad, Settings › General had no Drivers entry** after the first install (2026-11-27). Apple's forums give three known causes: iPadOS bugs, which were fixed in 18.1; driverd failing to load the extension, which shows in a sysdiagnose; and the app's settings page not being built. Apple's past workaround for the last one is a Settings bundle, which forces the app to have a page in Settings, so the app now has one. **The toggle was on the app's own page, Settings › Apps › OP-1 Driver,** on iPadOS 27.2.1, not under General. Whether the Settings bundle was needed for it isn't known. Not run on the iPad yet.

## The driver claims the OP-1, reads it at full speed, and still stalls (OP1Driver, iPad, iPadOS 27.2.1, 2026-11-26)

The log is `probe-results/driver-ipad-2026-11-26/op1driver-2026-11-26T162958Z.txt`. It was the prototype's first run, with the driver turned on in Settings › Apps › OP-1 Driver.

**ADR 0004's first question: yes, a driver can claim the OP-1 on the iPad.** The driver matched the OP-1's USB device ahead of iPadOS's camera stack, opened it, set configuration 1 and opened interface 0, a still image interface (class 6/1/1). That interface has bulk in 0x89 and bulk out 0x0a, each with 512-byte packets, and interrupt in 0x83. GetDeviceInfo answered OK in 250 µs, with 237 bytes in two 16 KiB reads. It reported teenage engineering, OP-1, version 1.7.3, serial L1PXE14W, and 21 operations, five of them vendor ones (0x9801–0x9805).

**But first it claimed the OP-1's disk mode, and sent it a PTP command.** At 219 s the driver matched a device with the same IDs, `0x2367:0x0102`, whose interface 0 is mass storage (class 8/6/0x50, bulk in 0x87, bulk out 0x08). That's the "OP-1 Disk" the Mac saw on the way into MTP mode (2026-11-25, above). The driver sent its 12-byte GetDeviceInfo on that bulk out pipe, which a mass storage device takes as a malformed command block, and its first read failed with 0xe0005000. Six seconds later the OP-1 reappeared in MTP mode, and the driver claimed that. Nothing was seen to change on the OP-1. **Fixed the same day:** the driver now checks for a still image interface before it opens or sends anything, and gives any other device back.

**ADR 0004's second question: no, reading 16 KiB at a time doesn't avoid the stall.** The read test opened a session and found `tapes/2026-220#01/track_4.wav` (handle 0x32, 22,056,500 bytes) in 0.37 s. Then it read the track with GetObject, 16 KiB per USB read:

| Read | Result |
| --- | --- |
| 1 | 1.169 s, 18.9 MB/s, 1,348 USB reads, SHA-256 `9aecf102…ecb69497`, the recorded copy |
| 2 | Stalled: USB read 1,057 got nothing in 5 s and timed out (0xe00002d6), after 17,301,492 bytes of the file |

- **The stall came on a 16 KiB boundary:** the 1,056 reads before it got 17,301,504 bytes of the data container, exactly 1,056 × 16 KiB, with every read full.
- **So the size of each host read isn't the trigger on the iPad,** which narrows H10 back down. The OP-1 stalled mid-transfer with only 16 KiB reads, the same as libmtp's, and on a host where nothing else, not even ImageCaptureCore, touched it.
- **What's left between this run and libmtp's 100 clean reads on the Mac:** the host (iPad against Mac), libmtp's 512-byte first read, which offsets every later read, and the timeout. Here it was 5 s per read. So whether the OP-1 would have gone on after a longer pause isn't known, though ImageCaptureCore's stalls never recovered in 60 s.
- **What still never stalled:** GetPartialObjects of 16,000 bytes, 54 passes and 400 MiB on the Mac and the iPad, though they're far too slow.
- **Speed is fine:** 18.9 MB/s, as fast as ImageCaptureCore's whole-file reads.

**What the driver gives that ImageCaptureCore didn't:** control of the pipes after a stall. It can abort the transfer, clear the endpoint, send PTP's USB class requests (Cancel, Get Device Status, Device Reset), and resume with GetPartialObject from the last byte received. None of that has been tried yet.

**Built the same day, at the owner's yes: recovery after a stall.** It uses only standard USB and PTP requests, none of them writes. When a read stalls, the driver:
1. Aborts both bulk pipes and clears both endpoints.
2. Sends PTP's Cancel Request (class request 0x64) for the stalled transaction.
3. Polls Get Device Status (0x67) until it answers OK, up to 50 times, 100 ms apart.
4. Drains what's left on the bulk in pipe.

The read test then resumes the file with one GetPartialObject from the last byte received. It allows up to 5 recoveries a read, checks every read by SHA-256 as before, and logs each stall, recovery and resume. It stops if the OP-1 isn't ready after a recovery. It builds and signs, and hasn't run yet.

## Recovery clears the pipes and the OP-1 says it's ready, but sends no more data (OP1Driver, iPad, iPadOS 27.2.1, 2026-11-26)

The log is `probe-results/driver-ipad-2026-11-26/op1driver-2026-11-26T163904Z.txt`, the recovery build's first run. The disk-mode fix held: the driver started only on the OP-1 in MTP mode.

- **Read 1 stalled,** after 13,615,092 bytes of the track: 831 full 16 KiB reads of the data container, then nothing in 5 s. So it's on a 16 KiB boundary again, and on the first read of the connection, so it isn't how many reads came before.
- **Recovery went as planned, each time in about 0.2 s:**
  - Aborting the pipes answered 0xe00002c2, a bad argument, most likely because nothing was pending once the read had timed out.
  - Clearing both endpoints worked.
  - The Cancel Request was accepted.
  - Get Device Status answered OK, 0x2001, on the first poll.
  - Nothing was left to drain.
- **But the OP-1 sent nothing more.** Each of the 5 resumes was a GetPartialObject from byte 13,615,092. The command went out, and no data came back in 5 s, though seeking that far should take about 0.8 s (2026-11-26, above). The test stopped after 5 recoveries, 32 s into the read.
- **The driver lost the OP-1 12 s later.** The log doesn't say whether that was a replug.

**What it shows:** after a stall, the OP-1's control endpoint answers, and PTP's own status says it's ready. But its bulk data doesn't flow, even for a new request after a Cancel. So the stuck part is past what clearing the host's pipes reaches: in the OP-1's MTP engine, or in how it feeds its bulk in endpoint. That fits ImageCaptureCore's stalls never recovering either.

**Not tried yet:**
- A small request after recovery, such as GetStorageIDs, to tell "no data at all" from "no file data".
- PTP's Device Reset Request (class request 0x66), which ends the session, then a new OpenSession.
- A USB port reset, which may take the OP-1 out of MTP mode, as libmtp's reset did on the Mac.

**Built the same day, at the owner's yes: Device Reset.** It's still only standard USB and PTP requests, and none of them writes. After a stall, the read test now:
1. Runs the same recovery as before.
2. Sends a small request, GetStorageIDs, to see whether any data flows.
3. Sends PTP's Device Reset Request (class request 0x66), which ends the session, then polls Get Device Status until it answers OK.
4. Opens a new session, sends GetStorageIDs again, and finds the track again, in case its handle changed.
5. Resumes the read with GetPartialObject.

It builds and signs, and hasn't run yet.

## After a stall the OP-1 answers no MTP request at all, even after a Device Reset (OP1Driver, iPad, iPadOS 27.2.1, 2026-11-26)

The log is `probe-results/driver-ipad-2026-11-26/op1driver-2026-11-26T164408Z.txt`, the Device Reset build's first run.

- **Read 1 stalled after 4,456,436 bytes,** 272 full 16 KiB reads, on a 16 KiB boundary again.
- **The same recovery as before:** clearing the pipes worked, Cancel was accepted, and Get Device Status said OK at once.
- **Then GetStorageIDs got nothing,** not even a response, in 5 s. So after a stall it isn't only file data that stops: the OP-1 answers no MTP request on the bulk pipes.
- **The Device Reset Request was accepted,** and Get Device Status said OK on the second poll.
- **Then OpenSession got no response either,** nor did another GetStorageIDs. The test stopped.

**What it shows:** after a stall, the OP-1 takes commands on its bulk out pipe, and answers USB and PTP class requests on its control endpoint. Get Device Status even says it's ready. But its MTP side never answers again, whatever the request, even after PTP's own reset. Nothing a host can send through standard requests brings it back. Only leaving MTP mode and entering it again does. A USB port reset is the only thing left untried, and on the Mac a reset took the OP-1 out of MTP mode (2026-11-25).

**How often the driver stalls:** 3 of the 4 whole-file reads in today's three runs stalled, after 17.3, 13.6 and 4.5 MB. ImageCaptureCore stalled about 1 read in 3, and libmtp on the Mac none in 100.

**Where that leaves ADR 0004:** the driver claims the OP-1 and reads at full speed, but it stalls at least as often as ImageCaptureCore, and it can't recover a stall either. The one host and reader known not to stall is libmtp on the Mac. Its request sequence, and its 512-byte first read, are the differences the driver hasn't copied yet.

## Copying libmtp's reads in the driver (built 2026-11-26, not run)

**What libmtp does for each file,** from `probe-results/libmtp-reads-2026-11-25/libmtp-debug-excerpt.txt`:
1. **GetObjectPropsSupported (0x9801)** for the file's format, which answers 38 bytes.
2. **GetObjectPropValue (0x9803),** which answers an 8-byte value, most likely ObjectSize (0xDC04).
3. **GetObject.** It reads the start of each container in **512 bytes**, then 16 KiB at a time. Responses come in one 512-byte read.

**A new hypothesis, H13: a stall comes when a host read ends exactly where the OP-1 finishes a 16 KiB block of its own.**
- Every stall so far ended on a 16 KiB boundary of the transfer: ImageCaptureCore's on the Mac (2026-11-25), and all three of the driver's today, which were 1,056, 831 and 272 full reads into the data. **Corrected below:** the driver's three only look that way, because it didn't count what a failed read got.
- The driver's 16 KiB reads all end on those boundaries.
- libmtp's 512-byte first read puts every later read 512 bytes off them, and libmtp never stalled in 100 reads.
- A GetPartialObject of 16,000 bytes ends mid-block, in a short packet, and those never stalled either.

**Built, at the owner's yes:**
- The driver takes the size of each container's first read from the app (selector 3). It's 16 KiB by default, and 512 for libmtp's reads.
- The read test has three modes:
  1. **16 KiB reads,** as in today's runs.
  2. **libmtp's reads, 512 bytes first.** This is the default, and it changes only the read sizes.
  3. **libmtp's reads and requests.** It adds 0x9801 and 0x9803 before each GetObject. Both only read, and both are standard MTP, but they aren't in ADR 0002's list of operations.
- A stall now ends the test, since no recovery worked.

It builds and signs, and hasn't run yet.

## libmtp's 512-byte first read: 44 clean reads, then a stall (OP1Driver, iPad, iPadOS 27.2.1, 2026-11-26)

The log is `probe-results/driver-ipad-2026-11-26/op1driver-2026-11-26T170610Z.txt`, in mode 2, libmtp's reads: 512 bytes first, then 16 KiB.

- **Reads 1 to 44 worked,** 1.198 to 1.310 s each, about 17.5 MB/s. Every one matched the recorded copy's SHA-256 (`9aecf102…ecb69497`).
- **Read 45 stalled** after 16,859,636 bytes of the track: 512 + 1,029 × 16 KiB of the data container, then a read that timed out after 5 s.
- **Speed:** about 0.08 s a read slower than the 16 KiB mode's 1.17 s.

**It's far better, but not a fix.** With 16 KiB reads, 3 of 4 whole-file reads stalled today. Here, 1 of 45 did. Even at ImageCaptureCore's rate, 1 in 3, 44 clean reads in a row would happen by chance about 2 times in 100 million. So where the host's reads end matters a great deal. But libmtp on the Mac went 100 for 100, and this stalled at 45.

**A correction: the driver's stall positions don't show a 16 KiB boundary.** The driver threw away whatever a failed read got before it timed out. So every stall it logged looked as if it came at the end of a read, on a boundary of the read pattern: 16 KiB before, and 512 + n × 16 KiB here. Where in the data the OP-1 really stopped isn't known for any of the four. The Mac's kernel did count the bytes in its stalled transfers (2026-11-25), so those 16 KiB multiples stand, though they may be the Mac's 16 KiB memory pages. H13, a stall when a host read ends on one of the OP-1's 16 KiB blocks, is unproven either way. **Fixed the same day:** the driver now keeps what a failed read got, and the log gives the stall's offset in the data and past a 16 KiB boundary.

**What's left from libmtp:** its two requests before each GetObject (mode 3), and the Mac host itself.

## libmtp's reads and requests: 100 of 100 on the iPad (OP1Driver, iPad, iPadOS 27.2.1, 2026-11-26)

The log is `probe-results/driver-ipad-2026-11-26/op1driver-2026-11-26T171052Z.txt`, in mode 3, libmtp's whole pattern. Before each GetObject it sent GetObjectPropsSupported (0x9801) for the WAV format and GetObjectPropValue (0x9803) for ObjectSize, then read 512 bytes first and 16 KiB after.

- **100 of 100 reads worked, in one session.** That's 2.2 GB, each read 1.176 to 1.283 s, 1.249 s on average, 17.7 MB/s. Every one had the recorded SHA-256 (`9aecf102…ecb69497`). It's the first run of whole-file reads on the iPad with no stall, by any path.
- **The two requests answered OK:** 26 bytes of supported properties, the 38-byte container libmtp got, and an 8-byte ObjectSize.
- **Against the other modes:** at the 16 KiB mode's 3 stalls in 4, or ImageCaptureCore's 1 in 3, 100 clean reads couldn't happen by chance (about 10⁻⁶¹ and 10⁻¹⁸). At mode 2's 1 stall in 45, they would about 1 time in 10. So libmtp's read pattern clearly matters. Whether its two requests matter on top of it isn't shown yet.

**What it means for ADR 0004:** all three questions now have a working answer on the iPad.
1. The driver claims the OP-1.
2. With libmtp's pattern, whole-file reads didn't stall in 100 tries.
3. It reads at 17.7 MB/s.

What isn't known: which part of the pattern matters, whether it holds over more runs and other files, and whether writes behave.

**Next, to separate the two:** more 100-read runs of mode 2 and mode 3, each on its own connection.

## Repeat runs: modes 2 and 3, 400 of 400 on the iPad (OP1Driver, iPad, iPadOS 27.2.1, 2026-11-26)

The log is `probe-results/driver-ipad-2026-11-26/op1driver-2026-11-27T010427Z.txt`, one launch with two connections. On each connection it ran mode 2 (512 bytes first) for 100 reads, then mode 3 (the two property requests as well) for 100, in the same session. The OP-1 left MTP mode and entered it again between the connections, and the track's handle changed from 0x32 to 0x6f.

- **All four runs were 100 of 100,** each read with the recorded SHA-256, 1.12 to 1.32 s, 17.6 to 17.7 MB/s on average. That's 8.8 GB with no stall.
- **Totals so far:** mode 2 has 1 stall in 245 reads (the fourth run's stall at read 45, then 200 clean). Mode 3 has none in 300.
- **Mode 2 stalls less often than 1 in 45.** At that rate, 200 clean reads in a row would happen about 1 time in 90. Its rate looks more like 1 in a few hundred.
- **The data can't separate modes 2 and 3.** If mode 2 stalls 1 time in 245, mode 3 would still get 300 clean reads by luck about 3 times in 10. Telling them apart would take thousands of reads of each.
- **Speed:** the two requests cost nothing measurable.

**What it means:** the 512-byte first read is most of the fix, maybe all of it. Whether the two requests help on top of it isn't known, and more runs of this size won't settle it. ImageCaptureCore's 1 stall in 3 and the 16 KiB mode's 3 in 4 are out of reach of either.

**What a stall would still cost:** nothing recovers one but leaving MTP mode and entering it again, so even a rare stall ends the copy, and the person must reconnect. A read changes nothing on the OP-1, so nothing is lost.

## Writes through the driver: built, not run yet (OP1Driver, 2026-11-26)

Step 1 of `docs/plans/driver-transport.md`, for ADR 0004's fourth question.
- **The driver now sends a data phase** through a new selector 4: the command, then a data container in 16 KiB writes, the first with the 12-byte header, and a zero-length packet when the container is a multiple of 512 bytes, as libmtp does. It waits up to 60 s for the response after the data, not 5 s, since the OP-1 may write to flash first, and it times the sending and the wait apart.
- **The app's write test** reads track 4 with libmtp's whole pattern and checks it's the recorded copy. Then, 5 times, it makes `tapes/driver-test`, sends the track into it as `track_4.wav`, checks its listed size, reads it back and matches it by SHA-256, deletes the file and the folder, and checks the folder is gone.
  - It won't start if `tapes/driver-test` already exists or all 8 slots are taken, so it changes nothing that's already there.
  - It stops at the first failure. After a USB failure, as in a stall, it sends nothing more and says what's left. After a refusal it deletes what it made, once.
- Builds for iOS.

## Writes through the driver: 5 of 5 on the iPad (OP1Driver, iPad, iPadOS 27.2.1, 2026-11-26)

The log is `probe-results/driver-ipad-2026-11-26/op1driver-2026-11-27T022950Z.txt`. `tapes/` held 2 of 8 tapes, and the source read as the recorded copy (`9aecf102…ecb69497`) in 1.33 s.

- **All 5 cycles worked.** Each made `tapes/driver-test`, wrote the 22,056,500-byte track into it, read it back with the same SHA-256, deleted the file and then the folder, and found the folder gone. `tapes/` ended as it began.
- **SendObject took 2.18 to 2.35 s, 9.4 to 10.1 MB/s:** 2.12 to 2.28 s sending, in 1,347 writes of up to 16 KiB, then 62 to 70 ms until the OP-1 answered. ImageCaptureCore wrote the same track on the iPad in 2.99 s, 7.4 MB/s (2026-11-08), so the driver is faster at writing too.
- **The read-backs** took 1.26 to 1.28 s, as the read runs did, with no stall.
- **The OP-1 then left MTP mode cleanly** while the driver held it, the owner reports. The log shows the driver's service gone after that.
- **The wait for the answer after the data is short:** about 70 ms after 22 MB. The 60 s limit has plenty to spare. The production driver can keep it, or use a smaller one with room to spare.

**What it means for ADR 0004:** question 4 has a working answer. SendObjectInfo, SendObject and DeleteObject work through the driver, for a folder and a full-size track, and the OP-1 leaves MTP mode cleanly. All four of its questions now have working answers on the iPad. Not tried: replacing a file that's there, `tape.json`, and a whole tape restore, which steps 5 and 6 of the plan cover through FieldTapeKit.

## FieldTapeKit through the driver: level 1 passes, and 100 of 100 reads (FieldCheck, iPad, iPadOS 27.2.1, 2026-11-26)

Step 5 of `docs/plans/driver-transport.md`, the first run of FieldTapeKit itself through FieldTapeDriver. The log is `firmware/1.7.3/runs/fieldcheck-2026-11-27T034420Z.txt`, and level 1's report is `fieldcheck-2026-11-27T034521Z.json` and `.md`. FieldCheck embedded the driver, and the prototype's was off.

- **FieldCheck found the OP-1 through the driver** 38 s after launch, once the OP-1 was plugged in and in MTP mode: "Connected: OP-1, firmware 1.7.3, serial L1PXE14W, through FieldTapeDriver". There was no authorization prompt, and none of ImageCaptureCore's own reports, such as its catalog or PTP events, which it logged before.
- **Level 1: 18 pass, 0 changed, 0 fail,** against the 1.7.3 baseline. `device.identity` passed with the driver's USB product string as the name: it's "OP-1", as ImageCaptureCore reported. `device.operations` says all 13 operations FieldTapeKit sends are listed.
- **The repeated read of track 4, whole: 50 of 50, twice,** 100 reads and 2.2 GB, each with the recorded SHA-256 (`9aecf102…ecb69497`), 1.17 to 1.30 s a read, about 17.5 MB/s. With the property requests and GetObjectInfo before each read, that's as fast as the prototype's.
- **Partial reads cost the same as before:** `read.speed` read 1 MiB chunks at 1.9 MB/s, about 58 ms more for each MiB of offset, as through ImageCaptureCore. That's the OP-1, not the transport, so whole-file reads stay the way to read.
- **`session.implicit` passed, but it no longer tests what it says** through the driver. It checks that a listing works with no OpenSession from the session, which is still true, but `DriverTransport` opened the session first. Its expectation needs rewording for the driver, with step 7's expectations.

**Totals through the driver on this iPad:** whole-file reads of the 22 MB track, with libmtp's whole pattern, 400 of 400 (300 in the prototype, 100 through FieldTapeKit), and none stalled.

## FieldTapeKit's writes through the driver: every check passes (FieldCheck, iPad, iPadOS 27.2.1, 2026-11-26)

Step 6 of `docs/plans/driver-transport.md`. The log is `firmware/1.7.3/runs/fieldcheck-2026-11-27T035724Z.txt`, with level 2's report `fieldcheck-2026-11-27T035938Z` and level 3's `fieldcheck-2026-11-27T040001Z`, each `.json` and `.md`. The copies FieldCheck made, two tracks, an album side and a 78 MB archive, stay in the owner's Downloads, since audio from the OP-1 isn't committed.

- **The conformance suite's reads: 19 of 19.** It copied the largest tape off into a 78,327,574-byte `.reelarchive` that matches the OP-1, both album sides, and track 4 of `2026-220#01`, with the recorded SHA-256.
- **The writing conformance checks: 6 of 6,** on the scratch tape `tapes/conformance`. They made an empty tape, duplicated the smallest tape, restored its archive as a new tape, moved a duplicate off into an archive, deleted a duplicate keeping the original as its match, and restored over the scratch tape after archiving it, then put the empty tape back with a confirmation. Every copy and restore matched by SHA-256, 22,056,632 bytes a tape. **That's the project's first success criterion, a whole tape copied off and restored byte for byte, met on the iPad,** without the stall that stopped FieldCabinet's restores (2026-11-18).
- **Level 2: 9 pass, 2 not run,** against the 1.7.3 baseline. The two not run are the long 6-minute track, which wasn't asked for, and the album, which is off on 1.7.3. `write.exact` read 5 files back byte for byte, `write.refused-name` got 0x2002 for `track_5.wav`, the presets came back converted as before, and free space fell by what was written.
- **`write.speed`: 4.2 MB/s for 705,644-byte tracks,** 147 to 200 ms each, as through ImageCaptureCore on 2026-11-15 (153 to 185 ms). A small write's time is mostly its requests. The prototype wrote the 22 MB track at about 10 MB/s.
- **The reconnect between levels worked through the driver:** after the OP-1 left MTP mode, FieldCheck logged it disconnected, and 2.4 s later connected again. Level 3 then passed 6 of 6: new handles, the 13-character name cut to 12, the tape kept byte for byte, and both delete checks.

**Through the driver on this iPad, every FieldCheck level and both conformance suites pass,** and no request has stalled.

## The driver's expectations pass on the OP-1, and a new level 1 baseline (FieldCheck, iPad, iPadOS 27.2.1, 2026-11-26)

Step 7 of `docs/plans/driver-transport.md`. The log is `firmware/1.7.3/runs/fieldcheck-2026-11-27T041221Z.txt`, and the report `fieldcheck-2026-11-27T041231Z.json` and `.md`.

- **Level 1: 21 pass, 0 changed, 0 fail,** in 33.9 s, 12 s longer for `read.no-stall`.
- **`device.interface`:** interface 0, bulk in 0x89, bulk out 0x0A, 512-byte packets, as the prototype saw.
- **`read.property-requests`:** 11 properties for the WAV format, 0xDC01, 0xDC02, 0xDC04, 0xDC03, 0xDC05, 0xDC07, 0xDC08, 0xDC09, 0xDC0B, 0xDC41 and 0xDC44, in that order, with ObjectSize, 22,056,500 bytes in 8. They're the 11 the simulated OP-1 guessed, in another order.
- **`read.no-stall`:** 10 of 10 whole reads of track 4, 1.22 to 1.27 s each, the same bytes. That's 410 of 410 through the driver.
- **`session.implicit`:** the driver's OpenSession answered 0x2001, a fresh session, since FieldCheck had just connected.

**The level 1 baseline was saved from this run,** at the owner's choice. FieldCheck's file held level 1 only, so only that section of `firmware/1.7.3/baseline.json` was replaced, with its copy in FieldCheckKit. Levels 2 and 3 keep their 2026-11-15 baselines, which the runs through the driver matched. Apart from the three new checks, level 1 changed only in fields that vary: free space, timings, and the transport.

## A full 1.7.3 baseline through the driver, with the 6-minute track (FieldCheck, iPad, iPadOS 27.2.1, 2026-11-26)

The log is `firmware/1.7.3/runs/fieldcheck-2026-11-27T042310Z.txt`, with level 2's report `fieldcheck-2026-11-27T042605Z` and level 3's `fieldcheck-2026-11-27T042713Z`. One launch ran level 1, level 2 without the long check, level 3, then level 2 with the long check and level 3 again, with the OP-1 leaving MTP mode and entering it again before each level 3. The first level 2 and level 3 reports weren't kept.

- **Every level passed against the old baseline:** level 1 21 of 21, level 2 9 of 9 and then 10 of 10 with the long check, level 3 6 of 6 twice. Level 2 refused to run a second time while its scratch tapes waited for level 3, as it should.
- **`tape.track-limit`:** a full 6-minute track, 127,008,044 bytes, written in 20.0 s with the write's own read-back, and read back byte for byte in 6.4 s, the same SHA-256 as the 2026-11-15 baseline. It's the largest write through the driver: 9.4 MB/s, against the probe's 7.4 MB/s through ImageCaptureCore. FieldCheck's memory peaked at 425 MB, from 298 MB before it.
- **The owner saved the launch as the new 1.7.3 baseline,** all three levels from these runs, and it replaces `firmware/1.7.3/baseline.json` and FieldCheckKit's copy whole. Against the old one, nothing changed but fields marked as varying, and `album.write-exact`'s reason for not running: album writing is off on 1.7.3.

## Entering MTP mode from the app (paused 2026-11-08: possible, a future feature)

**Status:** paused by the user as too fragile for now, and kept as a possible future feature for the framework. What works: detecting a plugged-in OP-1 over USB MIDI, `greet`, and switching it into MTP mode with `mode`, from both the Mac and the iPad. What doesn't yet: on the iPad, ImageCaptureCore never saw the OP-1 after any switch in that session. Even MTP mode entered with the buttons failed until the OP-1 was restarted. Not tested: Leave MTP mode (closing the session), and a full app-triggered switch on a freshly restarted OP-1. To pick this up, start there, and restart the OP-1 whenever it shows connected but the app sees nothing. **The MIDI code was removed from the probe on 2026-11-08,** at the user's request, so it can't recreate the stuck state. That was `OP1MIDI.swift` (the `TESysEx` encoder and the CoreMIDI client), its tests, and the MIDI toggle and Enter and Leave MTP mode buttons. The format and bytes are kept below, and the Mac tools `tools/op1-midi-listen.swift` and `tools/op1-sysex.swift` remain. They only send when run by hand. The probe still logs each device's USB IDs.

Outside MTP mode, the OP-1 Field is a standard USB audio and MIDI device: USB product ID 0x8102, with interfaces "Audio In 0", "OP-1 Out 0" and "OP-1 Midi". In MTP mode it becomes 0x0102. FieldKit, Teenage Engineering's Mac app, sees it over MIDI and switches it with a SysEx request through CoreMIDI. Its log names the request `greet`. iPadOS has CoreMIDI and supports class-compliant USB MIDI, so an app can do the same.

**Message format**, from the OP-1's replies (captured with `tools/op1-midi-listen.swift`) and FieldKit's binary:
`F0 00 20 76 02 40 <flags> <request ID low 7 bits> <command> <payload> F7`
- `00 20 76` is TE's manufacturer ID, and `02` is the OP-1 Field's device ID.
- **Flags:** 0x40 marks a request, 0x20 says a request ID is present, and the low 5 bits are the ID's high bits.
- **Replies** clear 0x40 and start the payload with a status byte (0 is OK). Then comes the data, 7-bit packed: a byte holding the high bits, then up to 7 bytes.
- **Commands**, from FieldKit's list: 0x01 greet, 0x02 echo, 0x03 dfu, 0x04 mode, 0x05 rtc. **Never send 0x03.** It's probably the firmware updater.

**`greet` (0x01, no payload)** replies with text: `product:OP-1;mode:normal;serial:L1PXE14W;dsp_serial:…;os_version:1.7.3;sw_version:1.7.3;hw_rev:6;sku:TE002AS002`. FieldKit sends it on every connect.

**`mode` (0x04, payload `[0x01, value]`)** enters MTP. FieldKit picks the value from the USB product ID and the firmware version. For the OP-1 Field it uses 2 on firmware 1.5.7 or later and 3 before that, as read from FieldKit's x86_64 code. That comparison's direction is my reading of the disassembly.

**Verified on the Mac:** `tools/op1-sysex.swift` sent `f0 00 20 76 02 40 7d 30 04 00 01 02 f7` and got `… 3d 30 04 00 f7` (status OK). The OP-1 re-enumerated as 0x0102 and showed MTP connected. FieldKit's own clicks had the same reply and timing in the capture.

**In the probe (removed since):** the app started CoreMIDI beside ImageCaptureCore. When an "OP-1" MIDI endpoint appears, it logs it, sends `greet`, and shows "OP-1 plugged in, not in MTP mode". **Enter MTP mode** greets, checks the product is OP-1, sends `mode`, and logs how long ImageCaptureCore takes to find the device. Tests use the captured bytes.

**First iPad run (2026-11-08, `probe-results/midi-mtp-ipad-2026-11-08/`):** CoreMIDI found the OP-1 3.7 s after launch, under the name "OP-1", and `greet` replied in about 15 ms. `mode [0x01, 0x02]` returned OK, and the OP-1 left USB MIDI 2.8 s later. **But ImageCaptureCore never reported the device.** 17 s later it was back on MIDI, after the user left MTP mode. Earlier runs show ImageCaptureCore finding the OP-1 when the user enters MTP mode with its buttons while the app runs, so hot-plug works. Either the SysEx route gives a different MTP mode, or the device needs something more. Next checks:
- What the OP-1's screen shows after the iPad's command. **Answered: "MTP, connected"**, so the OP-1 entered MTP mode and something on the iPad opened a session with it. The app's ImageCaptureCore browser just didn't report it. If nothing is reported within 20 s, the probe now logs the browser's device list, restarts the browser with every device type and location, and logs the list again 10 s later.
- `tools/op1-icc-list.swift`, macOS's ImageCaptureCore listing devices with USB IDs, run after entering MTP mode by SysEx and then by the buttons. The probe also logs USB IDs when it finds a device now.
- Value 3 instead of 2, in case my reading of FieldKit's firmware comparison is backwards.

**Second iPad run (same folder, `probe-2026-11-08T163657Z.txt`):** same result. The mode command was accepted and MIDI was gone 0.8 s later. After 20 s the browser listed **0 devices**, and still 0 ten seconds after restarting it with every device type and location. So the app's ImageCaptureCore doesn't see the device at all, even though the OP-1 shows MTP connected. Next: enter MTP mode with the buttons while the probe runs, which now logs the device's USB IDs, and compare that with the 0x0102 the SysEx route gave on the Mac.

**Third iPad run (`probe-2026-11-08T164023Z.txt`): the buttons didn't work either.** The user entered MTP mode with the OP-1's buttons (MIDI gone from 4.7 s to 35.7 s), then by the app (accepted; the OP-1 showed connected). ImageCaptureCore reported neither, and the browser listed 0 devices. Before CoreMIDI was added, the probe found the OP-1 entering MTP mode by its buttons with the app running (`probe-results/create-tape-ipad-2026-11-08/`, Removed at 35.6 s and Found at 63.9 s). So the SysEx route isn't the cause. The app's open CoreMIDI client is the likely one, perhaps because it keeps iPadOS's USB MIDI driver attached to the device. The probe now has a **MIDI** toggle (saved between launches) to run with CoreMIDI off. It also disposes its MIDI client as soon as the mode command is accepted, and starts it again when MTP ends.

**Fourth iPad run (`probe-2026-11-08T164755Z.txt`): MIDI off, still not found.** The app was relaunched with CoreMIDI never started, and the user entered MTP mode with the OP-1's buttons. ImageCaptureCore reported nothing. So the app's MIDI client isn't the cause. Next: OP-1 in MTP mode before the app launches, which is the setup that always worked; then a cable replug; then an iPad restart, in case iPadOS's camera service is stuck.

**Resolved: the OP-1 was stuck (`probe-2026-11-08T171539Z.txt`).** Relaunching the app, replugging the cable and restarting the iPad didn't help. Restarting the OP-1 did: with MTP mode entered by its buttons before launch, ImageCaptureCore found it 0.6 s after browsing started, as USB `2367:0102`, and the probe passed. While stuck, the OP-1 showed MTP connected but iPadOS never offered it to apps, whichever way MTP mode was entered. The product ID matches the one the SysEx route gave on the Mac, so both routes give the same MTP mode. The likely trigger is the Mac session just before the first failed iPad run: two FieldKit switches, our `mode` command, and FieldKit leaving MTP through libmtp. That isn't proven. For the framework: if the OP-1 shows connected but nothing appears, tell the user to restart the OP-1. The probe's CoreMIDI client was a false lead.

**Leaving MTP mode:** FieldKit has no SysEx for it. Its only exit is libmtp's `LIBMTP_Release_Device`, which sends CloseSession and releases the device. In the earlier Mac capture, the user left MTP mode from FieldKit: MIDI vanished at 3.9 s and returned at 9.0 s, with no MIDI traffic in between. So closing the MTP session probably ends MTP mode. The probe's **Leave MTP mode** button calls ImageCaptureCore's `requestCloseSession` and logs whether the OP-1 comes back over MIDI. It hasn't been run yet.

Open questions:
- Does the iPad's CoreMIDI see the OP-1 the same way? **Yes:** the name is "OP-1" and the replies match the Mac's. Its endpoint name may differ, so the probe matches names starting with "OP-1".
- `rtc` (0x05) probably syncs the OP-1's clock. FieldKit logs "syncRTC". It's untested here.

## Questions for the real app

- Does GetObject work for full-size tapes? It worked on a 22 MB track at 18.8 MB/s (2026-11-14), and holds the whole file in memory. A full 127 MB track hasn't been tried. Reading in GetPartialObject chunks avoids holding it, but every read costs time in proportion to where it ends (2026-11-14, above), so chunked reads of large files are slow.
- Is `mixdown/` stored byte for byte like `tapes/`, and is 5.8 MB/s representative of large writes?
- Does a side written over MTP last past leaving MTP mode, or does the OP-1 put its own back (2026-11-16, above)?
- Does the OP-1 use a written file without a restart, and does replacing a tape track need `tape.json` updated?
- Do writes work the same from iPhone?
- Can the app keep the device if it's backgrounded mid-transfer? `ICDeviceBrowser` has suspend callbacks that the probe ignores.
