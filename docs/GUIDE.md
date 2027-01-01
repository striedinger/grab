# Grab guide

Everything Grab can do, in more detail. New here? Start with the [readme](../README.md).

## On the Mac

- Press ⇧⌘2, choose Screenshot, Scrolling or Record, then drag an area, click for the full screen, or press and hold on a window. Press ⇧⌘2 again to stop a recording. A red line marks the area being recorded; it is never in the video. Results go straight to the clipboard.
- The preview in the corner works like the macOS one: click to edit, drag it into any app or to the Trash, swipe right to put it away, right-click for more.
- Finished files: `~/Pictures/Grab`. Unedited recordings and the search index: `~/Library/Application Support/Grab`.
- Unedited recordings stay on this Mac un-blurred, so Blur can be switched off again.
- Turn on Camera to see yourself right away. Drag the picture into place, tap it to fill the video and tap again to go back, before or during a recording. Right-click it for its shape and size.
- While recording, pick Arrow, Box, Spotlight, Text or Pen to explain things. Marks stay until you click the tool again (or press Esc); ⌘Z removes the last one. Hold ⌥ and drag for a quick arrow. The same tools work on finished videos in the editor.
- The watermark covers the whole picture, so it can't be cropped out. It can be text, a logo and the date; you can also put it in one corner or the center.
- Scrolling: drag over the part that scrolls (or hold on a window), scroll down, then press Return or Done. Esc cancels. Title bars and sidebars that stay in place appear once.
- The colored dot next to the drawing tools picks the color for the next mark, in screenshots, live recordings and the video editor. The highlighter keeps its own.
- Steps, in the screenshot editor, drops 1, 2, 3 with each click. Pin to Screen (in the editor's ••• menu, or right-click a preview or a capture in the library) keeps a screenshot floating: drag to move, scroll to resize, Esc to close.
- The timestamp goes in any corner: turn it on in either editor, or for all new captures in Settings. On videos it runs like a clock.
- Keys shows the shortcuts you press, live while you record and in the finished video. With Keys on, press one before you start to see how it looks. It needs Input Monitoring permission. Ordinary typing is never shown or kept.
- Clean up voice removes background noise and evens out volume. Blur Room blurs what is behind you on camera. Both run on this Mac.
- Translate, in the screenshot editor, replaces the text in place. In the video editor, Captions has a Language. macOS downloads a language the first time you use it; after that it works offline.
- Write-Up, in the video editor, turns what you said into a summary, steps or a bug report. Check it before you send it: a small on-device model writes it.
- Search in Captures also finds things by what they are about: "invoice page" finds the billing settings. These show under Related.
- Zoom, in the video editor, moves in on one spot: click Zoom, then drag the frame to what matters and its corners to choose how close. Zoom to clicks adds these for you, and each can be changed or deleted.
- On the editor's timeline, drag a zoom or mark to move it and its ends to change how long it lasts. Delete removes the selected one, Space plays, and the arrow keys step one frame.
- Shortcuts, drawings, the watermark and the timestamp are put into the video while you record, so it is ready almost as soon as you stop. With Blur on, that only works when nothing private was found.
- Changing part of a video later only re-encodes that part. A watermark, a timestamp or Blur touches every frame, so those take longer.

## On iPhone and iPad

- Add brings in screenshots and videos from Photos. From other apps, such as Files, share them to Grab.
- Pictures: Arrow, Box, Text, Steps, Highlight, Draw, Blur, Black Out and Crop. With no tool chosen, drag a mark to move it or tap it to delete it. The shield has Blur private info, Watermark and Timestamp.
- Videos: Zoom, Arrow, Box, Spotlight, Text and Pen, on a timeline like the Mac's. The sliders button has the same options as pictures, plus captions and the transcript.
- Record opens Apple's picker, which asks each time and offers the microphone. iOS lets apps record the whole screen only: no single windows, no clicks to zoom to, and no camera bubble over other apps. The Simulator can't record.
- Record can also go in Control Center: edit Control Center, Add a Control, Grab.
- Captures stay inside the app, with the originals un-blurred. Share always makes a finished file with your latest edits first.
- To finish on the Mac: choose Connect iPhone in the Mac's menu, scan the code with the iPhone's Camera, then use Share, Send to your Mac. Videos and pictures arrive with their originals and every edit still changeable. The Mac's own watermark settings apply there.
- Captures go straight over the local network, encrypted with a key that is only in the code. The Mac listens only while a device is connected or the code is on screen. Disconnect on either side at any time.
- If the iPhone couldn't look for names, the Mac blurs the capture again itself when it arrives.
- If people's names can't be recognized on the device yet, the app says so next to Blur. Check for them yourself then.

## For developers

- `Sources/GrabCore` is the engine, with no interface of its own. `Sources/Grab` is the Mac app. `iOS` is the iPhone and iPad app.
- The iPhone app shares `GrabCore` and the editor's model (`EditorModel.swift`, `Languages.swift`) with the Mac app.
- `swift test` runs the tests: logic, media, on-device models, privacy and speed. Some need Apple Intelligence or a downloaded language.
- `GRAB_HOME=/some/folder` makes the app use a separate library, away from your real captures.
- In debug builds, `GRAB_SNAP=/some/folder` saves a picture of every screen and quits.
