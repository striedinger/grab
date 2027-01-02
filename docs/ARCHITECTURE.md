# How the code is put together

Grab is written in Swift and uses only what Apple ships with the system. There are three parts:

- `Sources/GrabCore` is the engine. It reads text, finds private things, draws on videos and saves files. It knows nothing about windows or buttons, which makes it easy to test.
- `Sources/Grab` is the Mac app.
- `iOS` is the iPhone and iPad app. It uses the same engine, and borrows `EditorModel.swift` and `Languages.swift` from the Mac app.

The tests are in `Tests/GrabCoreTests`.

## Finding your way around

| To change | Start in |
|---|---|
| The capture bar and choosing an area | `Grab/SelectionOverlay.swift` |
| Taking a screenshot | `Grab/Capturer.swift` |
| Recording | `Grab/RecordingSession.swift`, `GrabCore/MovieWriter.swift` |
| Scrolling captures | `Grab/ScrollCapture.swift`, `GrabCore/Stitcher.swift` |
| Finding and hiding private info | `GrabCore/Privacy.swift`, `Sensitive.swift`, `Names.swift`, `Scanner.swift` |
| Everything drawn on a video | `GrabCore/OverlayRenderer.swift` |
| Saving a finished video | `GrabCore/Exporter.swift`, `Splicer.swift` |
| Captures, files and search | `GrabCore/Library.swift`, `SearchIndex.swift` |
| iPhone to Mac | `GrabCore/Handover.swift` |

## Why it works the way it does

A few decisions explain most of the code.

**The original is never touched.** A recording is saved exactly as it was. Arrows, zooms and blurs are stored next to it as data, and the video you share is made from the two together. That's why you can still move an arrow a month later.

**An outdated file must never get out.** Say you turn on blur and copy the video a second later. The finished file doesn't have the blur yet. So whenever an edit isn't in the file, the library marks that capture as *stale*, and copying, dragging and sharing all wait until the file has been made again. If you add a new way to share something, make sure it waits too.

**Most of the work happens while you record.** Drawings, shortcuts, watermarks and timestamps go into the video as it's being recorded. When you stop, there's hardly anything left to do.

**After an edit, only the changed part is redone.** The exporter cuts the video at its key frames, re-encodes the stretch that changed and copies the rest as it is.

**Nobody should have to wait for a window.** The capture overlay is created when Grab starts and is simply brought forward when you press the shortcut. Anything slow, such as reading text, blurring or searching, happens off the main thread.

**Macs crash and batteries die.** Recordings are written a few seconds at a time, so you lose the last few seconds and not the whole thing.
