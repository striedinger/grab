<img src="docs/icon.png" width="96" alt="">

# Grab

Grab is a screenshot and screen recording app for the Mac. I made it for showing things at work, where the built-in tools only get you halfway. You take the screenshot, open another app to add an arrow, notice a customer's email address in the corner, and start over.

Grab does the whole job. Press a shortcut, drag over what you want to show, and it's on your clipboard. If it needs an arrow, or a zoom, or that email address blurred, you do it right there.

![Editing a recording in Grab. There's a red arrow and a green box on a billing page, and a timeline underneath.](docs/editor.png)

## What you can do with it

Most of the time you'll take a screenshot and paste it into a chat. Drag to pick an area, click to get the whole screen, or hold the mouse down on a window to get just that window. If the page is longer than your screen, choose Scrolling and scroll down; you'll get one tall picture.

Recordings are where it gets more interesting. You can draw on the screen while you talk, and it ends up in the video. You can have your camera in the corner, and you see yourself *before* you start, so there are no surprises. Afterwards you can trim it, zoom in on the small print, or add captions of what you said. If someone would rather read than watch, Grab can write up your recording as a summary, a list of steps or a bug report.

It also looks for things you probably didn't mean to share, like names, email addresses, card numbers and photos, and blurs them:

<img src="docs/blur.png" width="560" alt="The same billing page twice. On the right, the customer's name, email, card number and all the amounts are blurred.">

It's good at this, but it isn't perfect, so please have a look before you hit send.

And when you need that screenshot from three weeks ago, search for a word that was in it. If you can't remember one, describe it. "Invoice page" will usually get you there.

There's an iPhone and iPad app too. You can mark up screenshots on your phone, or send them to your Mac and finish there.

## Where your captures go

Nowhere. They're files in your Pictures folder. Grab has no account and no server, and it doesn't track you. The blurring, captions and write-ups all run on your own Mac, using models that come with macOS. When you send something from your phone, it goes directly to your Mac over Wi-Fi, encrypted.

## Installing it

I don't have a download for you yet, so for now you have to build it. That sounds worse than it is: if you have Xcode, it's three commands and about a minute of waiting.

You'll need macOS 26 or newer and [Xcode 27](https://developer.apple.com/xcode/). Automatic names, write-ups and searching by description also need Apple Intelligence turned on. Everything else works without it.

```bash
git clone https://github.com/striedinger/grab.git
cd grab
scripts/build.sh --install
```

That puts Grab in your Applications folder and opens it. The first time, it'll ask for permission to record your screen, because macOS won't let it see anything otherwise. Once you've said yes, press **⇧⌘2** and drag.

To get a newer version later, quit Grab, run `git pull` and then that last command again.

For the iPhone app, open `iOS/Grab.xcodeproj`, pick your own team under Signing & Capabilities for both targets, and run it on your phone. It needs iOS 27.

## Things people might wonder

**Will it mess with my normal screenshot shortcuts?** No. ⇧⌘3, ⇧⌘4 and ⇧⌘5 keep working exactly as they do now. If ⇧⌘2 clashes with something, you can change it in Settings.

**Blurring took forever the first time. Is that normal?** Yes, sorry. After an install or update, macOS spends up to a minute or so getting its models ready. It only happens once, and then it's quick.

**Could someone un-blur what I sent them?** The original isn't in the file you share. What was there is replaced with a few averaged colors. For something like a password, I'd still use Black Out, which leaves nothing at all. Your own Mac does keep the original, in `~/Library/Application Support/Grab`, so you can change your mind later.

**My Mac crashed while I was recording!** Open Grab again. The recording should be there, missing only the last few seconds.

**How do I get rid of it?** Quit Grab and drag it to the Trash. Your captures stay in `Pictures/Grab`. If you want the originals gone as well, delete the folder mentioned above.

## Is it finished?

Not really. It works well on the Mac, and that's where most of the testing has gone. The iPhone app has mainly been tried in Apple's simulator, so expect a rough edge or two. If you find one, [tell me about it](https://github.com/striedinger/grab/issues/new/choose).

If you'd like to read more, [the guide](docs/GUIDE.md) goes through everything Grab can do, and the [changelog](CHANGELOG.md) has what's new. If you'd like to help, [start here](CONTRIBUTING.md).

Grab is free and open source under the [MIT license](LICENSE).
