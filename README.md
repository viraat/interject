# Interject

A Mac menu bar app for dictating and typing at the same time. Speech is transcribed on this Mac with Cohere Transcribe 2; audio is never saved or sent anywhere.

Press ⌥Space, talk, and type whenever you like. Press ⌥Space again (or ⌘↩) to insert the text into the app you were using, or esc to discard it.

This is an early version, built and measured on an M1 Pro with macOS 27. It needs Apple silicon and macOS 26 or later, and is not affiliated with Cohere.

## Install

There is no ready-made download yet, so you build it yourself. You need:

- a Mac with Apple silicon and macOS 26 or later
- [Xcode](https://apps.apple.com/app/xcode/id497799835) 26 or later, opened once so it can finish installing
- [Homebrew](https://brew.sh)
- about 3 GB of free space for the speech models

Then, in Terminal:

    brew install xcodegen
    git clone https://github.com/viraat/interject.git
    cd interject
    scripts/setup-models.sh
    scripts/build.sh
    cp -R build/Interject.app /Applications/
    open /Applications/Interject.app

A waveform icon appears in the menu bar. Press ⌥Space to start. macOS asks for the microphone the first time you dictate, and for Accessibility the first time text is inserted. Until you allow Accessibility, the text is copied for you to paste.

To save space, `scripts/setup-models.sh nano` installs only the small model (about 490 MB), which is enough for Fast mode.

### Update

Quit Interject from its menu, then in the `interject` folder:

    git pull
    scripts/build.sh
    rm -rf /Applications/Interject.app
    cp -R build/Interject.app /Applications/
    open /Applications/Interject.app

The app is signed with your Apple development certificate if you have one (Xcode › Settings › Accounts creates it for free). Without one it still runs, but macOS may ask for its permissions again after each update.

### Uninstall

Quit Interject, then delete `/Applications/Interject.app` and `~/Library/Application Support/Interject`.

## How it works

- `Core/LiveSession` finds speech (Silero VAD) and cuts it into segments. The model does not stream, so the open segment is transcribed again from its start every 0.3 s; words two passes agree on are shown as settled. A segment closes at a 0.8 s pause, at a keystroke, or at 12 s, and gets one final pass.
- `Core/TranscriptDocument` anchors each segment to a place in the text, so late words land before what was typed after them. Text the user has edited is never rewritten.
- `Core/Corrections` remembers one-word fixes to names and applies them to later speech.
- `App/` is the box, menu, shortcut, microphone and pasting.

The engine is [cohere-metal](https://github.com/BradleyFarquharson/cohere-metal) (MIT), pinned to one commit. Weights are Cohere's (Apache 2.0), converted by Muesli-HQ and checked by hash. Silero VAD (MIT) is converted by FluidInference.

## Testing

    cd Core && swift test                     # FUZZ=300000 for a long run
    swift run -c release replay ../App/Resources/silero-vad.mlmodelc <live model> <final model> clip.wav

A debug build (`CONFIG=Debug scripts/build.sh`) has a `--demo` mode that runs the real box on a recording with simulated typing; see `App/Demo.swift`.

## License

Copyright 2026 Viraat Aryabumi. Licensed under the [Apache License 2.0](LICENSE). Third-party parts are listed in [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt); the speech models are downloaded separately under their own license.
