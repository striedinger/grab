# Contributing to Grab

Thanks for helping! Bug reports, ideas, docs and code are all welcome. Everyone here follows the [code of conduct](CODE_OF_CONDUCT.md).

## Report a bug or suggest something

[Open an issue](https://github.com/striedinger/grab/issues/new/choose). Check first whether someone already has.

Please don't attach captures with private information. For security problems, follow [SECURITY.md](SECURITY.md) instead.

## Change the code

You need macOS 26 or later and Xcode 27. [How Grab is built](docs/ARCHITECTURE.md) shows where things are.

```bash
scripts/build.sh && open build/Grab.app   # build and run the Mac app
swift test                                # run the tests
```

Some tests need Apple Intelligence, a downloaded language or photos on your Mac. They're skipped when those are missing.

**Keep your own captures out of it.** `GRAB_HOME` makes Grab use another folder:

```bash
GRAB_HOME=/tmp/grab-dev build/Grab.app/Contents/MacOS/Grab
```

**Permissions.** macOS remembers screen recording permission by signature. With an Apple Development certificate in your keychain, you allow it once. Without one, you may have to allow it again after each build.

**Look at every screen.** In a debug build, `GRAB_SNAP=/some/folder` saves pictures of Grab's screens and quits. Use it with a `GRAB_HOME` that has captures in it.

## Send a pull request

1. For anything big, open an issue first, so we can agree on the idea before you put in the work.
2. Keep each pull request to one thing.
3. Add a test when you change the engine, and run `swift test`.
4. For changes people can see, add a picture or short recording, and a line in [CHANGELOG.md](CHANGELOG.md).

## What fits Grab

- **Simple first.** A new control has to earn its place. Could it just work instead?
- **Native.** Use the system's own controls, glass and behavior.
- **Private.** Nothing leaves the device unless someone sends it. No analytics, accounts or remote services.
- **Fast and small.** No dependencies. If a change could slow something down, measure it; `PerfTests` and `ScaleTests` print timings.

By contributing, you agree that your work is under the [MIT license](LICENSE).
