# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

All-Day Recorder: an iPhone app that listens all day, transcribes romanized Hinglish on-device, groups speech into conversations, detects commitments ("I'll send it tomorrow") and turns them into reminders, and writes daily summaries. Everything runs on-device. Finished days are encrypted.

## Build

There is a single app target, `MyApp`, in `AllDayRecorder.xcodeproj`. It targets iOS 27 and bundle id `com.vidhu.alldayrecorder`. There is no test target and no linter.

```sh
xcodebuild -project "AllDayRecorder.xcodeproj" -scheme MyApp \
  -destination 'generic/platform=iOS Simulator' build
```

- The only SPM dependency is WhisperKit (argmaxinc). Code that uses it is wrapped in `#if canImport(WhisperKit)`, and without it the app falls back to Apple's `SpeechTranscriber` (`TranscriberProvider`).
- The `MyApp/` folder is a file-system-synchronized group, so new `.swift` files are picked up without editing `project.pbxproj`.
- Build settings: `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` and approachable concurrency are on. Types are MainActor unless marked otherwise, so any engine, pipeline, or storage type used off the main thread is declared `nonisolated` (often `@unchecked Sendable` with an `NSLock`). Follow this pattern for new non-UI types.
- `.gitignore` only excludes per-user and build output (`xcuserdata/`, `DerivedData/`, `build/`, `.build/`, `.swiftpm/`, `.DS_Store`). `project.pbxproj`, the shared `MyApp` scheme and `Package.resolved` are tracked normally.
- Several features behave differently on the Simulator: there is no Secure Enclave (Vault uses a software key), no real microphone, and FoundationModels may be unavailable. Real-device testing matters for capture, Vault, and background tasks.

## Architecture

**`AppEngine.shared`** (`Engine/AppEngine.swift`) owns everything: Vault, RecordingDatabase, CaptureService, ChunkWriter, LivePipeline, SpeakerRegistry, CommitmentScheduler, PowerGuard, and Summarizer. The UI, notification actions, and the background task all go through it. `MyApp.init` wires notifications, registers the BG task, and calls `launch()`.

**UI state** lives in `Mock/RecorderViewModel.swift`, the `@Observable` single source of state for every screen. `init(engine:)` binds it to the real engine, and the mock initializer fills it with fake data for `#Preview`. Views read from it and never touch the engine directly.

### Data flow

1. **Capture** (`Capture/`): `CaptureService` runs AVAudioEngine with background audio and feeds `EnergyVAD`. `ChunkWriter` writes 16 kHz mono speech into `.m4a` chunks, closing each one on silence or at max length (thresholds are in `STTConfig`). A chunk row moves `recording` → `pending`, or to `gated` (audio deleted) when there's too little voiced audio.
2. **LivePipeline** (`Pipeline/LivePipeline.swift`, an actor): `kick()` drains the queue. The stages are transcribe pending chunks → assign a conversation (a gap of more than 4 min starts a new one) → speaker attribution → commitment extraction → live note → summaries of closed conversations. **All stage state lives in SQLite**, so a crash or kill resumes on the next `kick()`. `PowerGuard` pauses heavy work when the phone is hot (thermal state serious or worse), even while charging, and in Low Power Mode until the phone is charging; the optional live note also waits for a nominal thermal state. Foundation Models is rate-limited in the background, so the pipeline backs off (`llmBlockedUntil`), and commitments run before summaries.
3. **NightlyJob** (BGProcessingTask `com.alldayrecorder.nightly`, while charging) drains the queue, re-transcribes the last 7 finished days with the accurate model, builds daily summaries, runs `SealJob`, then has `RetentionManager` delete old audio. The same pass minus re-transcription runs on app open (`runForegroundCatchUp`), because iOS may never run the BG task.

### Transcription

- `Transcriber` protocol with `WhisperKitTranscriber` as the primary implementation. Model choices are in `STTConfig`/`STTModelChoice`: **Hinglish Swift** (whisper-base fine-tune, bundled in `Resources/HinglishLive.bundle`), **Hinglish Prime** (Oriserve's Whisper large-v3 fine-tune, not turbo: 32 decoder layers; a 4-bit palettized Core ML build of about 889 MB from `nitinh/whisperkit-hinglish-coreml`, downloaded over unmetered Wi-Fi at launch and preferred once ready; code comments in `STTConfig` and `WhisperKitTranscriber` that call it large-v3-turbo with a 4-layer decoder are out of date), and **localFolder** (a model dropped into `Documents/LocalModels/<quality>/` via Finder file sharing). The model can be switched at runtime from Diagnostics for A/B comparison.
- `STTFilters` / `TranscriptCleaner` drop hallucinations such as low logprob, high no-speech probability, and blocklisted strings like "[Music]". Per-chunk stats (no transcript text) are stored for `DiagnosticsView`.
- `HinglishNormalizer` canonicalizes romanized spellings ("kyaa" → "kya") so search and keyword matching work.

### Speakers

`SpeakerEmbedder` runs the pyannote Core ML models in `Resources/SpeakerModels.bundle`. `SpeakerRegistry` holds enrolled voices (owner plus named people, enrolled via `EnrollmentRecorder`). `SpeakerAttribution`/`SpeakerTranscriptBuilder` label segments per conversation with a stateful active-speaker tracker, and NightlyJob replays it in time order. Embeddings are dropped when a day is sealed, so relabelling "Unknown" speakers only works on the same day.

### Summaries & commitments

`Summarizer` protocol, implemented by `FoundationModelsSummarizer` (Apple FoundationModels, on-device). `CommitmentDetector` runs a cheap keyword prefilter before the LLM. `CommitmentScheduler` posts "suggested commitment" notifications with actions handled by `NotificationHandler`, and confirmed commitments get reminders.

### Storage & security

- `RecordingDatabase` is raw `SQLite3` (no ORM) behind an `NSRecursiveLock`. Tables are audio_chunk, transcript, conversation, commitment, daily_summary, speaker_profile, speaker_segment, and seal_batch. Schema changes go in `createTables()` plus `migrate()`. Files use `completeUntilFirstUserAuthentication` protection so the pipeline can write while the phone is locked, and are excluded from backup.
- **Vault** uses envelope encryption. Each finished day gets a random data key wrapped to (a) a Secure Enclave P256 device key gated by `.biometryCurrentSet` and (b) a recovery key that is shown to the user once. Sealing needs only public keys, so `SealJob` runs in the background without Face ID, while reading sealed days needs Face ID or the recovery key. Today's data stays plaintext until the day ends. If Face ID is re-enrolled, the device key is invalidated and `RecoveryService` re-wraps day keys. Don't change the seal format constants (`sharedInfo`, format versions) without migration.
- `AppLock`/`LockView` gate the UI behind Face ID.

## Bundled models

`Resources/*.bundle/SOURCE.txt` records where each Core ML model came from: Oriserve Whisper-Hindi2Hinglish-Swift converted with `whisperkittools`, and argmaxinc `speakerkit-coreml` pyannote models. These are large binary files, so don't regenerate or edit them by hand. Their licenses and required attributions are in `THIRD_PARTY_NOTICES.md`; update it if a bundled model changes.
