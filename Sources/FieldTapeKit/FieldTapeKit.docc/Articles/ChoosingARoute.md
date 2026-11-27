# Choosing a Route

Reach the OP-1 through FieldTapeDriver or ImageCaptureCore, and know which a connection came through.

## Overview

FieldTapeKit can reach an OP-1 in MTP mode in two ways, each a ``FieldDevice/Route``:

- ``FieldDevice/Route/fieldTapeDriver``: FieldTapeKit's own USB driver, which your app embeds, as <doc:AddingTheDriver> shows. It reads the way libmtp does, and on an iPad Pro it read a 22 MB track whole hundreds of times with no stall. It runs only on iPads with an M-series chip, and only once the person turns it on in Settings.
- ``FieldDevice/Route/imageCaptureCore``: Apple's ImageCaptureCore, with no driver. It works on any iPhone, iPad or Mac, but large reads through it can stall, about one in three on an iPad (ADR 0004). After a stall, the OP-1 answers nothing until it leaves MTP mode and enters it again.

``FieldDevice/connections`` uses ``FieldDevice/Route/platform``: the driver on iOS and iPadOS, and ImageCaptureCore on macOS. Most apps never need anything else.

### When to choose ImageCaptureCore on iOS

Choose it where the driver can't run, or where the person can't get it running:

- **An iPhone, or an iPad without an M-series chip.** They can't load drivers, so ``FieldDevice/connections`` finds nothing there.
- **A fallback.** Offer it when the person can't turn the driver on, such as with a setting to connect without the driver.

FieldTapeKit can't tell whether the driver is installed, turned off, or unsupported, so your app decides, for example from a setting the person chooses:

@Snippet(path: "ChoosingARoute", slice: "choose")

Every listener to the same route shares one watch, so ``FieldDevice/connections`` and `connections(through: .platform)` are the same.

> Important: Only one route can hold an OP-1. While FieldTapeDriver is turned on in Settings, it claims the OP-1, and ImageCaptureCore doesn't see it. To use ImageCaptureCore on an iPad with your driver, the person turns the driver off first.

### What ImageCaptureCore needs on iOS

- **Camera access.** iOS treats an OP-1 in MTP mode as a camera, so ImageCaptureCore asks for camera access when watching starts. Add `NSCameraUsageDescription` to your app's Info.plist, saying why. If the person declines, the stream ends with ``FieldError/Code/notAuthorized``.
- **A plan for stalls.** FieldTapeKit's safety rules still hold: a stall ends the connection with ``FieldError/Code/disconnected``, nothing more is sent, and ``FieldError/changed`` says what changed. Tell the person to leave MTP mode on the OP-1 and enter it again, as `disconnected`'s recovery suggestion does.

> Note: Through ImageCaptureCore, FieldTapeKit has been checked on an iPad, with the driver turned off, and on a Mac. It hasn't been checked on an iPhone since ImageCaptureCore became a route.

### Know which route a connection came through

A connected device says which route it came through, in ``FieldDevice/route``. Use it to warn about stalls, or in a support log:

@Snippet(path: "ChoosingARoute", slice: "which")

Routes are values compared with `==`, not an enumeration, so more can be added later without breaking your code. Don't assume the two above are all there are.

## See Also

- <doc:AddingTheDriver>
- <doc:Performance>
- <doc:HandlingErrors>
