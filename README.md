# Grab

**Screenshots and screen recordings for people who show things at work.**

Press a shortcut, drag over what you want, and it's on your clipboard. If it needs an arrow, a zoom or a few things blurred out, that's one click away. Grab lives in your Mac's menu bar, and there's a companion app for iPhone and iPad.

![Grab's video editor, with an arrow, a box and a pressed shortcut on a recording](docs/editor.png)

## What it's good at

- **Grabbing anything.** Drag an area, click for the whole screen, or press and hold on a window. Long pages work too: scroll, and Grab stitches the page together.
- **Showing what you mean.** Draw arrows, boxes, spotlights and text while you record, or add them later. Zoom in on the part that matters.
- **Putting you in the picture.** Turn on your camera, see yourself before you start, and drag the bubble where you want it. Tap it to fill the screen.
- **Hiding private things.** Grab can find names, emails, card numbers, amounts and photos, and blur them for you.
- **Saving you the write-up.** It transcribes what you said, adds captions, translates, and turns a recording into a summary, steps or a bug report.
- **Finding it again.** Search your captures by what was on the screen, or just describe it: "invoice page".

<img src="docs/blur.png" width="560" alt="A billing screen before and after: the name, email address, card number and amounts are blurred">

## It stays on your Mac

There's no account and no cloud. Blurring, transcribing and writing all use the models built into your Mac. Sending something from your iPhone goes straight to your Mac over your own Wi-Fi, encrypted. macOS may download a language the first time you use it.

**Look before you share.** Blur catches most private information, but not always all of it, so give the result a quick check.

## Get it running

There's no download yet, so you build it yourself. You need macOS 26 or later and Xcode 27.

1. Get the code:

   ```bash
   git clone https://github.com/striedinger/grab.git
   ```

2. Build it:

   ```bash
   cd grab && scripts/build.sh
   ```

3. Open it:

   ```bash
   open build/Grab.app
   ```

macOS will ask you to allow screen recording. Turn on Grab in System Settings, then open it again. The camera, microphone and shortcut display each ask only when you first use them.

**For iPhone and iPad** (iOS 27): open `iOS/Grab.xcodeproj` in Xcode, choose your team for both targets, pick your device and press Run.

## Your first grab

1. Press **⇧⌘2**.
2. Choose Screenshot, Scrolling or Record.
3. Drag over an area, click for the full screen, or press and hold on a window.
4. Paste it anywhere. To edit it, click the preview in the corner.

To stop a recording, press **⇧⌘2** again. You can change the shortcut in Settings.

Finished files are in the `Grab` folder inside Pictures.

## Good to know

- Grab is young. The iPhone app has mostly been tested in Apple's simulator.
- Grab keeps the original, un-blurred recordings on your Mac so you can undo a blur. They're in `~/Library/Application Support/Grab`.
- If your Mac crashes while you record, the recording comes back next time, minus the last few seconds.

There's more in [the guide](docs/GUIDE.md), including every tool and how the code is organized.

## License

[MIT](LICENSE). Use it, change it and share it; just keep the copyright notice.
