<p align="center">
  <img src="docs/icon.png" width="128" alt="Grab's icon">
</p>

<h1 align="center">Grab</h1>

<p align="center">
  Screenshots and screen recordings for people who show things at work.<br>
  Small, fast and private. For Mac, with a companion for iPhone and iPad.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-black" alt="macOS 26 or later">
  <img src="https://img.shields.io/badge/iOS-27%2B-black" alt="iOS 27 or later">
  <img src="https://img.shields.io/badge/dependencies-none-brightgreen" alt="No dependencies">
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#your-first-grab">First grab</a> ·
  <a href="docs/GUIDE.md">Guide</a> ·
  <a href="#questions">Questions</a> ·
  <a href="CONTRIBUTING.md">Contribute</a>
</p>

![Grab's video editor, with an arrow, a box and a pressed shortcut on a recording](docs/editor.png)

Press a shortcut, drag over what you want, and it's on your clipboard. If it needs an arrow, a zoom or a few things blurred out, that's one click away.

## What it does

- **Grabs anything.** Drag an area, click for the whole screen, or press and hold on a window. Scroll a long page and Grab stitches it into one picture.
- **Shows what you mean.** Draw arrows, boxes, spotlights and text while you record, or add them later. Zoom in on the part that matters.
- **Puts you in the picture.** Turn on your camera, see yourself before you start, and drag the bubble where you want it.
- **Hides private things.** Grab finds names, emails, card numbers, amounts and photos, and blurs them.
- **Saves you the write-up.** It writes down what you said, adds captions, translates, and turns a recording into a summary, steps or a bug report.
- **Finds it again.** Search by what was on the screen, or describe it: "invoice page".

<p align="center">
  <img src="docs/blur.png" width="560" alt="A billing screen before and after: the name, email address, card number and amounts are blurred">
</p>

## Private by design

There's no account, no cloud and no tracking. Blurring, transcribing and writing use the models built into your Mac. Sending something from your iPhone goes straight to your Mac over your own Wi-Fi, encrypted.

> [!IMPORTANT]
> Blur catches most private information, but not always all of it. Look before you share.

## Install

There's no download yet, so you build Grab yourself. It takes about a minute.

**You need** macOS 26 or later and [Xcode 27](https://developer.apple.com/xcode/). Names, write-ups and search by description also need Apple Intelligence.

```bash
git clone https://github.com/striedinger/grab.git
cd grab
scripts/build.sh --install
```

This puts Grab in your Applications folder and opens it. A welcome window helps you allow screen recording. The camera, microphone and shortcut display each ask only when you first use them.

<details>
<summary><b>iPhone and iPad</b></summary>

1. Open `iOS/Grab.xcodeproj` in Xcode.
2. Under Signing & Capabilities, choose your team for both targets, "Grab iOS" and "Controls".
3. Pick your device and press Run.

</details>

<details>
<summary><b>Update or remove</b></summary>

To update, run `git pull`, then `scripts/build.sh --install` again.

To remove Grab, quit it and move it from Applications to the Trash. Your captures stay in `Pictures/Grab`. Grab's working files are in `~/Library/Application Support/Grab`, including originals from before anything was blurred.

</details>

## Your first grab

1. Press <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>2</kbd>.
2. Choose **Screenshot**, **Scrolling** or **Record**.
3. Drag over an area, click for the full screen, or press and hold on a window.
4. Paste it anywhere. To edit it, click the preview in the corner.

Press the shortcut again to stop a recording. You can change it in Settings. [The guide](docs/GUIDE.md) covers every tool and shortcut.

## Questions

<details>
<summary><b>How is this different from the screenshot tool my Mac already has?</b></summary>

Yours is great for a quick picture. Grab adds the things you'd otherwise open another app for: pointing things out while you record, zooming, blurring private information, captions, scrolling pages and search.

</details>

<details>
<summary><b>Does it keep ⇧⌘3, ⇧⌘4 and ⇧⌘5 working?</b></summary>

Yes. Grab uses its own shortcut and leaves those alone.

</details>

<details>
<summary><b>Why was blurring slow the first time?</b></summary>

macOS prepares its models once after each install or update, which can take about a minute. After that it's quick.

</details>

<details>
<summary><b>Can someone undo the blur in a file I shared?</b></summary>

The original isn't in the shared file; what was there is replaced by a few averaged colors. For something that really mustn't get out, use Black Out. The unblurred original stays on your Mac, so that you can change your mind.

</details>

<details>
<summary><b>What happens if my Mac crashes while I record?</b></summary>

The recording comes back when you next open Grab, minus the last few seconds.

</details>

## Status

Grab is young. Most testing has been on the Mac; the iPhone app has mainly been tested in Apple's simulator. See what changed in the [changelog](CHANGELOG.md).

## Contributing

Bug reports, ideas and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md), and see [how the code is organized](docs/ARCHITECTURE.md). For security problems, see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE). Use it, change it and share it; just keep the copyright notice.
