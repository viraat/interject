# Interject

A Mac menu bar app for dictating and typing at the same time. Speech is transcribed on this Mac with Cohere Transcribe 2; audio is never saved or sent anywhere.

Click in any text box, press ⌥Space and talk. Words appear in that box as you say them. Type whenever you like, in the same box: say "Hi, my name is", type `Virat`, and keep talking. Press ⌥Space again to stop.

Everything you type stays exactly as you typed it, and lands after what you had said so far. Every setting is in the menu bar menu.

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

A waveform icon appears in the menu bar. Press ⌥Space to start. The first time, macOS asks for Accessibility, which Interject needs to type into other apps and to see when you type, and for the microphone. It watches the keyboard only while you dictate, and never stores or sends what you type.

To save space, `scripts/setup-models.sh nano` installs only the small model (about 490 MB), which is all Fast, the default, needs.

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

- `Core/LiveSession` finds speech (Silero VAD) and cuts it into segments. The model does not stream, so the open segment is transcribed again from its start, every 0.1 s with Fast. A word is settled once two passes agree on it and the model's word timings say it ended 0.15 s ago with Quicker Words (the default, or 0.25 s when turned off): words appear about 0.26–0.36 s after they are said. Full has no word timings, so it passes every 0.3 s and goes by agreement alone. A segment closes at a 0.8 s pause, at a keystroke (reusing the latest pass when speech has already paused), or at 12 s.
- `Core/Weaver` decides what to type and when. It only adds text at the caret and never rewrites any, so it types settled words while the floating pill previews words still settling. A key pressed while speech is still being worked out waits briefly (at most 0.6 s) so that it lands after what was said before it. Speech waits while you are in the middle of typing a word, and resumes ~0.45 s after a letter (0.2 s after a space).
- `Core/VoiceCommands` matches spoken trigger phrases (such as "okay send" → Return, "okay new line" → Shift+Return, or "okay stop" → Stop Dictation) and holds back potential prefixes while live words settle so trigger words never leak into the text box.
- `Core/Corrections` remembers words and short phrases you backspace over and retype while dictating (or add in the Learned Words manager window), and replaces single- or multi-word mishearings automatically in later speech.
- `Core/TextStyle` handles Informal mode (less capitalization and punctuation, keeping `?` and sentence-ending periods), independent toggles for auto periods and ellipses (`…` / `...`), and vocal filler removal (`um`, `uh`, `ah`, `erm`, `hmm`).
- `App/Platform/Typist` types into the app in front and passes your own keys on in order. Spoken words are kept back while the caret is not in a text box.
- `App/` is the menu, shortcut and microphone.

The engine is [cohere-metal](https://github.com/BradleyFarquharson/cohere-metal) (MIT), pinned to one commit. Weights are Cohere's (Apache 2.0), converted by Muesli-HQ and checked by hash. Silero VAD (MIT) is converted by FluidInference.

## Testing

    cd Core && swift test                     # FUZZ=300000 for a long run
    swift run -c release replay ../App/Resources/silero-vad.mlmodelc <live model> <final model> clip.wav

A debug build (`CONFIG=Debug scripts/build.sh`) has a `--demo` mode that dictates a recording into a real app with simulated key presses; see `App/Demo.swift`.

## License

Copyright 2026 Viraat Aryabumi. Licensed under the [Apache License 2.0](LICENSE). Third-party parts are listed in [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt); the speech models are downloaded separately under their own license.
