# Nous Cut

[简体中文](../README.md) · [繁體中文](README.zh-Hant.md) · [English](README.en.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [Português (Brasil)](README.pt-BR.md)

**An open-source mobile video editor with conversational editing and a manual timeline.**

Nous Cut is built for people who are new to editing. Import your photos and videos, then ask for a change such as “mute the second clip and add captions,” or edit directly on the timeline. Both modes work on the same project. You can preview an AI draft before applying it.

## Screenshots

| iOS Home | iOS Chat Editing | iOS Timeline | Android Editor |
| :---: | :---: | :---: | :---: |
| <img src="screenshots/ios-home.png" alt="iOS Home" width="186"> | <img src="screenshots/ios-chat.png" alt="iOS Chat Editing" width="186"> | <img src="screenshots/ios-timeline.png" alt="iOS Timeline" width="186"> | <img src="screenshots/android-editor.png" alt="Android Editor" width="186"> |

## From clips to a finished video

1. Select photos and videos from your library. Open the prompt guide for examples by tool or selected clip.
2. Type or dictate what you want. The editor can ask you to choose a target when a person, clip, or time range is ambiguous.
3. Play the trial edit, apply it or discard it, then continue in either editing mode.
4. Save a draft or export in a format supported by your device.

## Editing capabilities

- **Timeline and picture.** Trim, split, replace, duplicate and reorder clips. Adjust speed, freeze or reverse a shot, and use overlays, transitions, masks, filters and keyframes.
- **Sound and captions.** Extract audio into its own track, edit from the waveform, change volume and fades, and generate captions. iOS can import SRT, ASS and WebVTT. Available audio tools vary by platform.
- **Cutouts and cleanup on iOS.** Choose a subject automatically or by tapping, refine the mask with a brush, use chroma key, or remove a selected area. Moving-object video cleanup and complex layouts have limits.
- **Reference video on iOS.** Analyze shots, key frames, on-screen text, speech and beats, then try your media in detected replacement slots. Link support varies by source.
- **Drafts and export.** Reopen a project and undo or redo edits. iOS exports video, GIF and Live Photos.

## Models and privacy

Configure a Chat Completions–compatible endpoint, API key and an editing model that supports tool calls. Add a vision model if the workflow needs visual context. The timeline and export run on the device. Chat requests send your instruction and relevant project context to your chosen provider, and vision requests can include selected frames. Full installers include each platform’s local models.

## Download and build

[Preview downloads](https://github.com/ZFzzz/Nous-Cut/releases/tag/mobile-preview-2026-12-01) · [Installation and verification](install-preview.md). iOS 0.4.0 requires iOS 16 or later and an ARM64 device. Join the two IPA parts and re-sign the result. Android 0.1.1 is a single APK for ARM64 devices on Android 8 or later.

The iOS app uses SwiftUI and UIKit. The Android app uses Kotlin and Jetpack Compose. Both use the Concat Rust editing engine. [iOS build](ios-source-build.md) · [Android build](android-source-build.md) · [Tool contract](../ai/concat-contract.json).

These are preview builds. Platform coverage can differ, and long-running jobs, device performance, and results from user-configured models are still being evaluated.

## License, credits and feedback

Nous Cut is distributed under [AGPL-3.0-or-later](../LICENSE). [Concat](https://github.com/jub0t/Concat) supplies the engine and the base of the Android app. [OpenCut](https://github.com/OpenCut-app/OpenCut) and [OpenFilm](https://github.com/openfilm/openfilm) supply subtitle components. [OpenMontage](https://github.com/OpenMontageInc/OpenMontage) informed the reference workflow. [Third-party notices](../ios/ThirdPartyNotices.md).

When reporting a bug, include your app and OS versions, device, steps, and expected result. Use shareable media and remove API keys.
