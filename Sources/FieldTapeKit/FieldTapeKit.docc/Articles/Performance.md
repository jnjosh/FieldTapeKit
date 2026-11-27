# Performance

How long transfers take, how much memory they use, and what to avoid.

## Overview

The OP-1 moves data over USB at a fixed pace, so the cost of every call is mostly its transfers. The figures here were measured on firmware 1.7.3, with an iPad Pro and an iPhone 17 Pro, and are a guide, not a promise.

### Transfer speeds

| What | Speed | A full 6-minute track, 127 MB |
| --- | --- | --- |
| Reading a whole file | about 20 MB/s | about 7 s |
| Writing a file | about 7 MB/s | about 18 s |

So a full tape of four tracks reads in about 25 seconds and writes in about 70. Read-back after a write, which is on by default, adds a read. Before a delete that relies on a copy, the OP-1 is read a second time: about 25 seconds more for a full tape (<doc:KeepingMusicSafe>). A tape's actual size depends on how long it is, so most tapes take far less.

### Whole files, not chunks

The OP-1 charges every partial read for everything before it in the file. A 1 MiB read at offset 8 MiB takes about as long as reading the first 9 MiB, about 59 ms more for every MiB of offset. Reading a large file in chunks would take time that grows with the square of its size.

So FieldTapeKit reads whole files with one request, in ``FieldDevice/copyItem(at:to:progress:)``, ``FieldDevice/contents(of:maximumSize:)``, ``FieldDevice/copyTape(_:to:compression:progress:)`` and the album calls. ``FieldDevice/contents(of:range:)`` is for small reads near the start of a file, such as a WAV header.

### Memory

A whole-file read or write holds the file in memory: at most one track, 127 MB, at a time. FieldTapeKit never holds two.

ImageCaptureCore, which FieldTapeKit now uses only on macOS, holds transferred data for a while after a transfer. Copying a 78 MB tape left an app holding about 130 MB more for a time, and three copies in a row peaked near 200 MB. Writing a full track raised an app's memory by about 250 MB, since a verified write holds both what was sent and what was read back. It's released later, but an app copying several large tapes should expect a peak of a few hundred megabytes.

### Stalls

Through ImageCaptureCore, which FieldTapeKit uses on macOS, a large read from the OP-1 sometimes stops partway:

- **When:** reads of large files, whole or in pieces as small as 64 KiB, at no fixed point. On 2026-11-25, about one whole read of a 22 MB track in three stalled.
- **What happens:** after about 60 seconds the request comes back empty, and every later request stalls the same way until the OP-1 leaves MTP mode. FieldTapeKit ends the connection there, with ``FieldError/Code/disconnected``, and sends nothing more.
- **What to do:** ask the person to leave MTP mode on the OP-1 and enter it again. That's enough, without unplugging or restarting it. Then find the OP-1 again in ``FieldDevice/connections``, and check ``FieldError/changed`` before trying again.
- **To see which request stalled:** FieldTapeKit logs every request, and keeps a notice when one goes 30 seconds without an answer. <doc:IntegratingWithYourApp> shows how to read the log.

The OP-1 can serve the same file without a stall when it's read the way libmtp reads it: 512 bytes first, then 16 KiB at a time, after two property requests. ImageCaptureCore can't be made to read that way. FieldTapeDriver does, which is why FieldTapeKit uses it on iPadOS: on an iPad Pro, none of 400 whole reads of a 22 MB track stalled, and it writes a large track at about 10 MB/s, against ImageCaptureCore's 7 MB/s. If a transfer through the driver does stall, the driver gives up after 5 seconds without data, not 60, and the connection ends the same way. <doc:AddingTheDriver> has the details.

### Listing

**Archives:** ``ReelArchive/details(contentsOf:)`` reads an archive's records and skips its tracks, about 30 ms for a full 508 MB archive on a Mac. ``ReelArchive/init(contentsOf:)`` reads and hashes all of it, about 0.24 s on a Mac and several times that on an iPhone, so use it for the archive you're about to restore, not to list them.

**Tapes:** ``FieldDevice/tapes()`` lists each tape's folder and reads its small `tape.json`, a request or two per tape, so it takes a moment with 8 tapes. Every call reads the OP-1 fresh, so cache the result in your app if you show it often, and list again after a change.

## See Also

- <doc:Concurrency>
- <doc:TheOP1>
