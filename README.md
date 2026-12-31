<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="logo/logo-light-text.png">
    <img src="logo/logo-dark-text.png" alt="Kala" width="220">
  </picture>
</p>

<p align="center"><b>Edit video, develop photos, and find any moment you filmed. In one native Mac app.</b></p>

<p align="center">
  <img alt="macOS 26" src="https://img.shields.io/badge/macOS-26-black">
  <img alt="Swift 6.2" src="https://img.shields.io/badge/Swift-6.2-orange">
  <img alt="No dependencies" src="https://img.shields.io/badge/dependencies-none-brightgreen">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue">
  <img alt="Status: early" src="https://img.shields.io/badge/status-early-yellow">
</p>

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/images/home-light.jpg">
  <img alt="Home, with recent work from every part of Kala" src="docs/images/home.jpg">
</picture>

Kala is for people who film, edit and publish on their own. It has a timeline that feels familiar, a photo page with the same colors, and a library that finds footage by what is in it: type "sunset at the beach" or "senang di pantai", and it shows the moment.

It is written in Swift with Apple's own frameworks and nothing else. The app is under 30 MB.

> **Status:** early, version 0.1. Kala has one maintainer. More than 500 tests run against it, but mostly with made-up media, so real cameras and drives will find things they did not. Expect rough edges.

## How it looks

| Studio | Archive | Photo |
| --- | --- | --- |
| <img alt="The video editor with a timeline" src="docs/images/editor.jpg"> | <img alt="The footage library with search" src="docs/images/archive.jpg"> | <img alt="A folder of photos, with one edited" src="docs/images/photo.jpg"> |

The pictures show made-up projects with free photos ([sources](Sources/Kala/Pictures/CREDITS.md)).

## What it does

**Studio, for video**
- A timeline with a magnetic main track, snapping, linked clips, transitions, freeze, reverse and split screen
- Color with wheels, looks, LUTs and camera log, computed in 32 bit on the GPU
- Captions from speech, word by word, with the current word highlighted
- Clean Voice, noise reduction, smooth slow motion with new frames, and beat marks that clips snap to
- Export for YouTube, Shorts and Reels, or a ProRes master, at the loudness platforms expect

**Photo, for RAW and JPEG**
- Pick and rate, develop, crop, give many photos one look, export
- The looks and wheels are those of the video editor. Your originals are never written to

**Archive, for all your footage**
- Search by meaning, in English and Indonesian, also when the drive is not connected
- Tags, collections, duplicates, and tidying of files after you agree with the list
- What Kala finds is kept in a hidden `.kala` folder beside the footage, so another Mac need not scan it again

**Home, for finding your way**
- Recent work from every part in one place, with what still needs you
- A guide to what Kala can do, by what you want to do, and one search over projects, footage and features (⌘K)
- Dark, light, or the theme of your Mac

**An agent, when you want one**
- Say "cut the pauses", and watch it work on your timeline with its own cursor. One undo takes all of it back
- It uses [Claude Code](https://claude.com/claude-code) through a local MCP server, and goes through the same commands as your mouse

## Your files and your privacy

- Editing, search, captions and voice cleaning run on your Mac. Kala has no account, no server and no telemetry.
- The agent is optional. Your request and what it reads of the project go to Anthropic. Pictures only go there when you allow it, for each project.
- Models are downloaded once, when you first use them: 356 MB for search, 575 MB for speech.
- Kala goes online for three more things, and only when you ask for them: memes and sound effects you search for, and a reference video whose link you paste.

## Try it

You need macOS 26 and Xcode 26 or its command line tools. Kala is developed on Apple silicon and has not been tried on Intel. There is no ready-made download yet.

```sh
git clone https://github.com/lazlanrafar/kala.git
cd kala
./run.sh
```

This builds `build/Kala.app` and opens it. Two features need one more thing:

| Feature | Needs |
| --- | --- |
| Captions and Tighten Speech | `brew install whisper-cpp` |
| The agent | [Claude Code](https://claude.com/claude-code), signed in |

## How it is built

| Part | With |
| --- | --- |
| App and panels | SwiftUI, SwiftPM, no Xcode project |
| Timeline | AppKit, one `NSView`: 500 clips scroll in about 5 ms on an M4 |
| Preview and export | AVFoundation with one Core Image and Metal compositor, so both show the same |
| Search | SQLite and EmbeddingGemma 2 through Core ML |
| Voice, noise, slow motion | Apple's voice isolation and VideoToolbox frame processors |

Start with [the architecture](docs/architecture/README.md). [The decisions](docs/decisions/README.md) say why things are as they are, and [the docs](docs/README.md) list the rest.

```sh
swift test              # more than 500 tests; some are sensitive to a busy Mac
swift test --filter KalaTests.TimelineTests
```

## Take part

Ideas, bug reports and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) tells how to begin. The most useful help right now is trying Kala with real footage and photos, from cameras and drives that the maintainer does not have.

## Credits

Search uses [EmbeddingGemma](https://huggingface.co/Ray00000/EmbeddingGemma-2-CoreML-ANE) by Google in a Core ML conversion, speech uses [whisper.cpp](https://github.com/ggml-org/whisper.cpp). The fonts are under the SIL Open Font License, with their license files beside them in `Sources/Kala/Fonts`. Example pictures are CC0 or public domain, listed in [CREDITS.md](designs/kala/CREDITS.md).

## License

[MIT](LICENSE). Models, fonts and other tools keep their own licenses.
