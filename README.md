# Interject

A Mac menu bar app for dictating and typing at the same time. Speech is transcribed on this Mac with Cohere Transcribe 2; audio is never saved or sent anywhere.

Press ⌥Space, talk, and type whenever you like. Press ⌥Space again (or ⌘↩) to insert the text into the app you were using, or esc to discard it.

This is an early version, built and measured on an M1 Pro with macOS 27. It needs Apple silicon and macOS 26 or later, and is not affiliated with Cohere.

## Set up

    scripts/setup-models.sh     # about 2.7 GB; add "nano" for only the small model
    scripts/build.sh            # needs Xcode and xcodegen; writes build/Interject.app

macOS asks for the microphone on first use, and for Accessibility the first time text is inserted.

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
