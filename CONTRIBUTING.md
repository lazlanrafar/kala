# Contributing to Kala

Thank you for looking. Kala is young, so a short issue before a large change saves work on both sides.

## Report a problem

Open an [issue](https://github.com/lazlanrafar/kala/issues) with what you did, what you saw and what you expected. Helpful: your Mac and macOS version, the camera and format of the file, and whether the drive was external. Please do not attach private footage; a few seconds of something harmless is enough.

## Build and test

```sh
./run.sh --no-open                              # builds build/Kala.app
swift build --build-tests
swift test --skip-build --filter KalaTests.EngineTests
```

- Some tests watch timing and can fail on a busy Mac. Run those again with `--no-parallel` before you believe them.
- `KALA_FOLDER=/tmp/kala-try build/Kala.app/Contents/MacOS/Kala` starts the app with an empty library of its own, so your projects stay untouched.
- Panels can be drawn into pictures by tests, with `KALA_RENDER=<folder>` or `HOME_SHOTS=<folder>`.

## What a change should keep

- Mouse and agent use the same commands (`Editor`, `Project`), and every edit can be undone.
- Preview and export show the same.
- Originals are never changed.
- Old projects open as before: new saved fields have a default.
- Nothing leaves the Mac without the user's consent.
- Reading, decoding and thumbnails stay off the main thread.
- No new dependency without a good reason. Prefer what macOS has.
- New logic comes with a test, and changed behavior with its page in `docs/`.

## Style

Look at the file you change and write like it: small types, few comments, and those say why. Words in the app read like a finished product: nouns for labels, short verbs for buttons. The design system is in [`designs/kala`](designs/kala) and `Sources/Kala/Theme.swift`.

By contributing you agree that your work is under the [MIT license](LICENSE) of this project.
