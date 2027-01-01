# How Grab is built

Grab is Swift all the way through, with no dependencies outside Apple's own frameworks.

```text
Sources/GrabCore    The engine: no interface, covered by the tests
Sources/Grab        The Mac app
iOS/App             The iPhone and iPad app
iOS/Controls        The Control Center button
Tests/GrabCoreTests Logic, media, privacy, on-device models and speed
scripts/build.sh    Builds Grab.app
```

The iPhone app uses `GrabCore`, and shares `EditorModel.swift` and `Languages.swift` with the Mac app.

## Where to look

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

## Ideas the code relies on

**Keep the original, make the finished file from it.** A recording is saved clean. Its edits sit beside it as data, and the finished file is made from both. That's why everything can be changed later.

**A file that's out of date must never be shared.** When an edit isn't in the finished file yet, such as a blur, the library marks that capture as stale. Copying, dragging and sharing wait until it's been made again.

**Do the work during the recording.** Drawings, shortcuts, the watermark and the timestamp go into the video while it's recorded, so it's ready almost as soon as you stop.

**Redo only what changed.** Video is split at key frames. Parts an edit doesn't touch are copied as they are.

**Never make people wait.** Showing the capture bar only brings forward a window that already exists. Reading text, blurring, naming and searching happen off the main thread.

**Expect to be interrupted.** Recordings are written in short pieces, so a crash loses seconds and not the recording.
