# Helping out

Thanks for being here! You don't have to write code to help. Telling me that something confused you is just as useful.

## If something's broken, or you have an idea

[Open an issue](https://github.com/striedinger/grab/issues/new/choose). It doesn't have to be polished. For a bug, what helps most is knowing what you did right before it happened.

Be careful with screenshots in issues, since everyone can see them. And if you've found a way to get at something private, please [report it privately](SECURITY.md) instead.

## If you want to change the code

You'll need macOS 26 and Xcode 27. There's nothing else to install.

```bash
scripts/build.sh && open build/Grab.app
```

Run the tests with `swift test`. A few of them need Apple Intelligence or a language you may not have downloaded, and those skip themselves.

You probably don't want your experiments mixed up with your real screenshots. Start Grab like this and it uses a separate folder:

```bash
GRAB_HOME=/tmp/grab-dev build/Grab.app/Contents/MacOS/Grab
```

If macOS asks for screen recording permission after every single build, it's because the app isn't signed with a certificate it recognizes. Sign in to Xcode with your Apple ID, create an Apple Development certificate, and the build script will pick it up.

I wrote down [how the code is put together](docs/ARCHITECTURE.md), which should save you some digging.

## Before you open a pull request

If it's a big change, open an issue first so we can talk about it. I'd hate for you to spend a weekend on something that doesn't fit.

Otherwise, keep it to one thing at a time and make sure the tests pass. If you changed something in the engine, add a test for it. If people will see the difference, include a picture, and add a line to the [changelog](CHANGELOG.md).

## What I care about

I'd like Grab to stay simple. When you're about to add a button, ask whether the app could just do the right thing without one.

It should also feel like it came with the Mac, stay quick, and never send anyone's captures anywhere. That means no analytics and no outside services, and so far no dependencies either.

Everyone here follows the [code of conduct](CODE_OF_CONDUCT.md). Anything you contribute is shared under the same [MIT license](LICENSE) as the rest.
