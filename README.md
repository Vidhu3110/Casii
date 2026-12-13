# All-Day Recorder

**An iPhone journal that listens all day, transcribes Hinglish on-device, and reminds you of what you promised out loud. Nothing you say leaves the phone.**

![Platform: iOS 27](https://img.shields.io/badge/platform-iOS%2027-000000?logo=apple&logoColor=white)
![Swift + SwiftUI](https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white)
![Inference: on-device](https://img.shields.io/badge/inference-on--device-2ea44f)
![Speech: Hinglish](https://img.shields.io/badge/speech-Hinglish-FF9933)
![Encryption: Secure Enclave](https://img.shields.io/badge/encryption-Secure%20Enclave-6f42c1)
![Cloud: none](https://img.shields.io/badge/cloud-none-lightgrey)

All-Day Recorder runs in the background from morning to night. It keeps only the stretches where someone is talking and transcribes them on the phone with Whisper models fine-tuned for Hindi–English code-switching. It groups the speech into conversations, labels who said each line, and turns the things you said you'd do ("kal tak bhej dunga") into reminders. Overnight, while the phone charges, it re-transcribes the day with a larger model and writes a summary. Then it seals the finished day with encryption that only your Face ID or your paper recovery key can open.

## Why

Most speech-to-text assumes one language per sentence, but everyday speech in India switches between Hindi and English mid-sentence. A microphone that is on all day also captures the most private data a phone can hold, so sending it to a server was never an option. This project takes the opposite defaults:

- Hinglish comes first.
- Every model runs on the phone.
- The design assumes that someone may one day pick up your unlocked phone or learn your passcode.

## Features

- **All-day capture.** A background audio session feeds an adaptive energy-based voice detector, and only speech is kept, as 16 kHz mono AAC chunks. A chunk closes after 2 s of silence or at 90 s. Chunks with too little voiced audio never reach Whisper, and their audio is deleted. You can pause for an hour, until tomorrow morning, or until you resume.
- **On-device Hinglish transcription.** [WhisperKit](https://github.com/argmaxinc/WhisperKit) runs Oriserve's Hindi2Hinglish fine-tunes:
  - a whisper-base model bundled with the app;
  - a 4-bit whisper-large-v3 model (889 MB), downloaded once over unmetered Wi-Fi.

  Output is romanized Hinglish in Latin script, not Devanagari.
- **Hallucination filtering.** A segment is dropped when any of these is true:
  - its log-probability is low;
  - its no-speech probability is high;
  - its compression ratio is high;
  - it repeats the same n-gram over and over;
  - it is stock filler such as `[Music]` or "Thanks for watching".

  An editable glossary corrects near-miss spellings of names and terms.
- **Conversations.** Speech is grouped into conversations, and a gap of more than 4 minutes starts a new one. Each conversation gets an on-device note: a title, one or two sentences, and up to three facts. A rolling live note is kept while the conversation is still going.
- **Who said what.** You can enroll your own voice (about 30 seconds) and the voices of people you talk to. Each line is labelled *You*, a name, or *Unknown*. Tapping *Who was this?* on an Unknown line teaches the app the voice and relabels matching lines from the same day.
- **Commitments become reminders.**
  - A keyword filter in Hinglish and English picks out candidate sentences.
  - Apple's on-device model extracts what you'll do and the day and time you said.
  - Code, not the model, turns phrases like "shaam 6 baje" or "parso" into dates.
  - You get a *Confirm / Dismiss* notification. Confirmed items become reminders with a *Done* action.
  - *Private notifications* hides what was said.
- **Daily summaries and search.** Each finished day gets a short summary addressed to you, plus highlights. Search covers the last 60 days and tolerates spelling differences (`kyaa` finds `kya`).
- **Sealed days.** Every finished day is encrypted under its own key. That key is wrapped to a Secure Enclave key behind Face ID and to a recovery key. See [Privacy & security](#privacy--security).
- **Heat- and battery-aware.** Heavy work pauses when the phone is warm, even on the charger. In Low Power Mode it waits until the phone is plugged in.
- **Diagnostics.** This screen shows:
  - each chunk's pipeline status, with its voice-detection and decoder statistics;
  - compute time and peak memory per model;
  - voice-match scores;
  - a runtime switch between models for A/B tests.

  You can also try your own converted model by dropping it into a folder through Finder file sharing.

## How it works

```mermaid
flowchart TD
    mic["Microphone<br/>AVAudioEngine, background audio"] --> vad["Voice activity detection<br/>EnergyVAD, adaptive noise floor"]
    vad --> chunks["Chunks<br/>ChunkWriter: 16 kHz mono AAC"]
    chunks -->|"too little speech"| gated["Gated<br/>audio deleted"]
    subgraph live ["LivePipeline actor, every stage's state in SQLite"]
        stt["Transcription<br/>WhisperKit, Hindi2Hinglish"] --> conv["Conversations<br/>a gap of more than 4 min starts a new one"]
        conv --> spk["Speakers<br/>WeSpeaker embedding + PLDA"]
        spk --> com["Commitments<br/>keyword filter, then Foundation Models"]
        com --> sum["Summaries<br/>live note, then conversation note"]
    end
    chunks -->|"pending"| stt
    com --> notif["Reminders<br/>actionable local notifications"]
    sum --> night["Nightly job, while charging<br/>re-transcribe, daily summary"]
    night --> seal["Seal finished days<br/>envelope encryption"]
    seal --> ret["Retention<br/>raw audio deleted after 1, 7 or 30 days"]
```

1. **Capture** (`Capture/`). `CaptureService` runs `AVAudioEngine` with the `audio` background mode and feeds `EnergyVAD`. `ChunkWriter` buffers the voiced audio, with a short pre-roll, into `.m4a` chunks. A finished chunk reaches Whisper only if it has at least 1 s of voiced audio, is at least 25 % voiced, and is loud enough.
2. **Live pipeline** (`Pipeline/LivePipeline.swift`). An actor drains the queue in this order:
   1. transcribe;
   2. assign a conversation;
   3. label speakers;
   4. extract commitments;
   5. refresh the live note;
   6. summarize closed conversations.

   Each chunk is a row that moves `recording → pending → transcribed → extracted` (or `gated` / `failed`). So when the app crashes or iOS kills it, work resumes at the next pass. Commitments run before summaries because Foundation Models is rate-limited in the background. When the pipeline hits that limit, it backs off until the reset time.
3. **Nightly job** (`Pipeline/NightlyJob.swift`). This is a `BGProcessingTask` that needs external power and starts no earlier than 2 AM. It runs these steps in order:
   1. finish the queue;
   2. re-transcribe the past 7 days with the large model (when the overnight model is set to *Accurate*, the default);
   3. write the daily summaries;
   4. seal finished days;
   5. delete raw audio past the retention window.

   iOS doesn't guarantee that the task ever runs, so the app repeats the same pass (without re-transcription) when it opens, and it also seals past days on every open.

A few engineering details:

- **Hardware placement.** WhisperKit runs on the CPU and the Neural Engine. iOS takes GPU access away from background apps, but not the Neural Engine. The large model's text decoder runs on the CPU, because fp16 on the Neural Engine returned `NaN` for stretches of real speech. Any `NaN` stretch that remains is decoded again with the bundled model, so it isn't lost.
- **Noise floor.** The detector's noise floor is the quietest level of the last 5 s ("minimum statistics"), capped, with a 0.3 s hangover. An earlier version averaged the "non-speech" frames instead. That let the soft parts of speech raise the threshold until most of a long monologue was gated away.
- **Voice matching.** Raw cosine similarity between voice embeddings bunched every speaker into the same narrow, high range. So each embedding is projected into PLDA space, centred on a background mean and L2-normalized. The ranges measured on real voices are recorded in `Transcription/SpeakerEmbedder.swift`. A short segment inherits the current speaker. A switch needs two agreeing segments, or one very strong match. When a conversation ends, a second pass relabels Unknown lines that closely match voices from the same conversation.
- **Due dates.** The language model only copies out the day and time words as they were spoken. `DueDateResolver` does the date arithmetic and the am/pm guess, which a small model tends to get wrong.
- **Structured output.** Summaries and commitment extraction use FoundationModels guided generation (`@Generable`) with greedy decoding. The instructions tell the model not to guess beyond what was said, and conversations under 25 words are shown verbatim instead of summarized.
- **Fallbacks.** Without Apple Intelligence, commitments fall back to the keyword matches, and the day summary is built from the conversation notes. Without WhisperKit, transcription falls back to Apple's `SpeechTranscriber` (en-IN).

## Privacy & security

### Nothing leaves the phone

The app has no server, no account, no analytics and no cloud API. Its only network requests download the large Hindi2Hinglish model and its tokenizer from Hugging Face, once, and only on unmetered Wi-Fi. Settings shows this as *Network calls: Model download only*. The database, the recordings and the models are excluded from iCloud and Finder backups.

### App lock

The journal opens with Face ID only. There is deliberately no passcode fallback, because someone who has watched you type your passcode shouldn't be able to read it. The recovery key is the only other way in. If the phone has no passcode, Settings warns that the lock can't protect anything.

### Envelope encryption

```mermaid
flowchart LR
    day["Day key<br/>random 256-bit, AES-GCM"] -->|"encrypts"| data["That day's transcripts, notes,<br/>commitments, summary and audio"]
    day -->|"wrapped to"| dev["Device key<br/>P-256 inside the Secure Enclave<br/>bound to current Face ID enrollment"]
    day -->|"wrapped to"| rec["Recovery key<br/>P-256, private half exists only on paper"]
```

- **Day keys.** Each finished day gets a random 256-bit key. The day's database rows and audio files are encrypted with AES-GCM under that key.
- **Two wrapped copies.** The day key is wrapped twice with ECIES: an ephemeral P-256 key agreement, then HKDF-SHA256, then AES-GCM.
  - One copy is wrapped to a **device key** created inside the Secure Enclave with `.biometryCurrentSet`. If a biometric-bound key can't be created, a passcode-gated Secure Enclave key is used instead.
  - The other copy is wrapped to a **recovery key**. Its private half is shown once, as 56 Crockford base32 characters with a checksum, and is never stored. The app keeps only the public half.
- **Background sealing.** Wrapping needs only public keys, so days are sealed in the background with nobody at the phone. Reading a sealed day needs the Secure Enclave key (Face ID) or the recovery key. That costs one Secure Enclave operation per day, and the result is cached until the app locks.
- **Face ID re-enrollment.** Re-enrolling Face ID invalidates the device key. After that, unlocking with the recovery key creates a new device key and re-wraps every day key to it.
- **Voice data.** Voice profiles are biometric data, and they must be matched while the phone is locked in a pocket. So profile centroids and per-line voice embeddings are sealed with a separate AES key. That key is stored in the Keychain as `AfterFirstUnlockThisDeviceOnly`: it is never synced or backed up, and it can't be read before the first unlock after a reboot. Per-line embeddings are deleted when their day is sealed.
- **Simulator.** The Simulator has no Secure Enclave, so the device key there is a software key in the Keychain. Settings reports which kind is in use.

### What stays plaintext, and when

Today's data has to stay readable, because the background pipeline transcribes, matches voices and runs the language model while nobody is there to unlock the phone. Until its day is sealed, it is protected by iOS Data Protection (`completeUntilFirstUserAuthentication`). A past day is sealed once everything for it is processed. After a 3-day grace period it is sealed regardless, so a stuck model can't keep text in plaintext indefinitely.

| Data | Before its day is sealed | After |
|---|---|---|
| Transcripts, conversation notes, commitment text, day summary | Plaintext in SQLite (Data Protection) | Encrypted under the day key |
| Raw audio | Plaintext `.m4a` (Data Protection) | Encrypted, then deleted after the retention window |
| Rolling live notes | Plaintext | Deleted |
| Per-line voice embeddings | Sealed with the background key | Deleted |
| Voice profiles | Name in plaintext, centroid sealed with the background key | Same |
| Timestamps, commitment due dates and status, speaker labels, per-chunk decoder statistics (no text) | Plaintext | Plaintext |
| Day highlights | Plaintext | Plaintext (known gap, not sealed yet) |

Notifications show the commitment text unless *Private notifications* is on. iOS stores notifications outside the app's encryption.

## Models

| Model | Role | Base | Size | Source | License |
|---|---|---|---|---|---|
| Hindi2Hinglish **Swift** | Live transcription until Prime is ready; `NaN` fallback | `openai/whisper-base` | ≈ 151 MB (Core ML, fp16), bundled | [Oriserve/Whisper-Hindi2Hinglish-Swift](https://huggingface.co/Oriserve/Whisper-Hindi2Hinglish-Swift), converted with [whisperkittools](https://github.com/argmaxinc/whisperkittools) → `Resources/HinglishLive.bundle` | Apache-2.0 |
| Hindi2Hinglish **Prime** | Live transcription once downloaded; overnight re-transcription | `openai/whisper-large-v3` | 889 MB (4-bit palettized), **downloaded at runtime, not in this repo** | [Oriserve/Whisper-Hindi2Hinglish-Prime](https://huggingface.co/Oriserve/Whisper-Hindi2Hinglish-Prime), Core ML build from [nitinh/whisperkit-hinglish-coreml](https://huggingface.co/nitinh/whisperkit-hinglish-coreml) | Apache-2.0 |
| Speaker embedder + preprocessor | 256-d voice embedding per segment | WeSpeaker ResNet34-LM ([pyannote/wespeaker-voxceleb-resnet34-LM](https://huggingface.co/pyannote/wespeaker-voxceleb-resnet34-LM)) | ≈ 9.3 MB (W8A16), bundled | [argmaxinc/speakerkit-coreml](https://huggingface.co/argmaxinc/speakerkit-coreml) `speaker_embedder/pyannote-v3` | CC BY 4.0 |
| PLDA projector | Projects embeddings to a 128-d space where voices separate | VBx PLDA ([BUTSpeechFIT/VBx](https://github.com/BUTSpeechFIT/VBx)), as used in [pyannote/speaker-diarization-community-1](https://huggingface.co/pyannote/speaker-diarization-community-1) | ≈ 0.2 MB (W32A32), bundled | argmaxinc/speakerkit-coreml `speaker_clusterer/pyannote-v4` | CC BY 4.0 (Argmax); upstream VBx: Apache-2.0 |
| Speaker segmenter | Bundled, **not used by the current code** | [pyannote/segmentation-3.0](https://huggingface.co/pyannote/segmentation-3.0) | ≈ 1.7 MB (W8A16), bundled | argmaxinc/speakerkit-coreml `speaker_segmenter/pyannote-v3` | CC BY 4.0 (Argmax); upstream: MIT |
| Apple Foundation Models | Conversation notes, daily summaries, commitment extraction | Apple's on-device language model | Part of iOS | System framework | Apple SDK terms |

`Resources/*.bundle/SOURCE.txt` records where each bundle came from. `SpeakerModels.bundle/background_mean.json` is this project's own centering vector for the PLDA space. License texts and attributions are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Tech stack

- **Language and UI.** Swift with SwiftUI and Observation. The build uses `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` with approachable concurrency, and non-UI types are `nonisolated` or actors.
- **Audio.** AVFoundation (`AVAudioEngine`, AAC chunks) with the background `audio` mode.
- **Speech.** WhisperKit 1.1 (Swift Package Manager) on Core ML and the Neural Engine. Apple's Speech framework (`SpeechTranscriber`) is the fallback.
- **Speakers.** Core ML models from SpeakerKit, called directly through `MLModel`.
- **Language model.** FoundationModels, using `@Generable` structured output.
- **Security.** CryptoKit (P-256, HKDF, AES-GCM), the Secure Enclave, the Keychain and LocalAuthentication.
- **Storage.** SQLite through the C API (`SQLite3`), with no ORM.
- **System.** BackgroundTasks (`BGProcessingTask`), UserNotifications (actionable categories), and Network (`NWPathMonitor`, so models download only on unmetered networks).

There are no other third-party dependencies.

## Requirements

- **Xcode 27** with the iOS 27 SDK. The deployment target is iOS 27.0.
- **An iPhone with Apple Intelligence** for conversation notes, daily summaries and commitment extraction. The code notes that this means iPhone 15 Pro or newer. Without it, the app falls back to keyword-only commitments.
- **Face ID and a device passcode** for the app lock and the Secure Enclave key.
- **About 1 GB of free space and Wi-Fi** for the one-time Prime download.

The Simulator is fine for UI work. It has no Secure Enclave (a software key is used instead) and no real microphone, and Foundation Models may be unavailable there.

## Build and run

```sh
git clone https://github.com/Vidhu3110/Casii.git   # about 140 MB: model weights are committed
cd Casii
open AllDayRecorder.xcodeproj
```

1. In **Signing & Capabilities** for the `MyApp` target, choose your own team and change the bundle identifier (`com.vidhu.alldayrecorder`) to one you own.
2. Let Xcode resolve the WhisperKit package. `Package.resolved` pins version 1.1.0.
3. Run the `MyApp` scheme on an iPhone.
4. Onboarding asks for microphone and notification access, records your voice, and shows your recovery key.

Command-line build:

```sh
xcodebuild -project AllDayRecorder.xcodeproj -scheme MyApp \
  -destination 'generic/platform=iOS Simulator' build
```

Tips:

- **Overnight pass.** *Settings → Diagnostics → Run overnight pass now* runs the nightly job immediately.
- **Your own model.** To A/B a model you converted yourself, copy it into `Documents/LocalModels/small/` through Finder file sharing, including `tokenizer.json`. Then pick *Local folder* in Diagnostics.

## Project structure

```text
AllDayRecorder.xcodeproj     Xcode project (single target and scheme: MyApp)
MyApp/
├── MyApp.swift              App entry: notification delegate, BG task registration, engine launch
├── RootTabView.swift        Onboarding → Face ID lock → app shell
├── Capture/                 Microphone session, chunk writer, voice-enrollment recorder, capture diagnostics
├── Pipeline/                LivePipeline actor, NightlyJob, EnergyVAD, commitment detector, due-date resolver,
│                            speaker attribution, Hinglish normalizer, PowerGuard, Transcriber/Summarizer protocols
├── Transcription/           WhisperKit transcriber, STT thresholds and hallucination filter, glossary correction,
│                            speaker embedder, Apple SpeechTranscriber fallback, model metrics
├── Summarization/           Foundation Models implementation of the Summarizer protocol
├── Reminders/               Commitment notifications (suggest, remind, expire)
├── Engine/                  AppEngine (owns everything), speaker registry, notification actions, listening log
├── Security/                Vault (envelope encryption), SealJob, recovery key and recovery flow, Face ID lock
├── Storage/                 SQLite database (schema and migrations), audio retention, backup exclusion
├── Models/                  Value types: chunks, transcripts, conversations, commitments, speakers, summaries
├── Mock/                    RecorderViewModel: @Observable state for every screen, bound to the engine or to preview data
├── Views/                   Screens: Today, Commitments, Days, Search, Settings, Diagnostics, Voices, Lock, Onboarding
├── Components/              Reusable SwiftUI pieces: app shell, conversation card, listening pill, waveform, timeline
├── DesignSystem/            Theme tokens, settings keys, relative-date formatting
├── Resources/               Bundled Core ML models: HinglishLive.bundle, SpeakerModels.bundle
├── Assets.xcassets
└── Info.plist               Background modes (audio, processing), BG task ID, file sharing
CLAUDE.md                    Architecture notes for AI-assisted development
THIRD_PARTY_NOTICES.md       Licenses and attributions for the bundled models and dependencies
```

## Status and limitations

- This is a personal project. It isn't on the App Store, and there is no test target yet.
- The voice detector is energy-based. The code marks it as a stand-in for a Silero Core ML model.
- iOS won't restart the microphone from the background. If an interruption can't be resumed automatically, the app posts a notification asking you to open it.
- Unknown speakers can only be relabelled on the same day, because voice embeddings are deleted when the day is sealed.
- Day highlights are not yet sealed (see the table above).
- Recording other people may require their consent where you live. The onboarding says so too.

## Acknowledgements and third-party licenses

This project stands on the work of others. The bundled and downloaded models keep their own licenses, and none of them is covered by this repository's terms. **[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)** has the full license texts, attributions and change notes that redistribution requires.

- **[Oriserve](https://huggingface.co/Oriserve)**: Whisper-Hindi2Hinglish-Swift and Whisper-Hindi2Hinglish-Prime, both [Apache-2.0](https://www.apache.org/licenses/LICENSE-2.0).
  - *Changes to Swift:* converted to Core ML with whisperkittools. Because Oriserve's `generation_config.json` has no `alignment_heads`, whisper-base's values were added for the conversion; they are used only for word timestamps, which the app doesn't use.
  - *Prime:* not redistributed here. The app downloads nitinh's Apache-2.0 Core ML build (4-bit mixed-bit palettization) and takes the tokenizer files from Oriserve's repository.
- **[OpenAI Whisper](https://github.com/openai/whisper)**: the base models, [MIT](https://github.com/openai/whisper/blob/main/LICENSE). Radford et al., *Robust Speech Recognition via Large-Scale Weak Supervision* (2022).
- **[Argmax](https://www.takeargmax.com)**: [WhisperKit](https://github.com/argmaxinc/WhisperKit) and [whisperkittools](https://github.com/argmaxinc/whisperkittools), both MIT.
- **Argmax [speakerkit-coreml](https://huggingface.co/argmaxinc/speakerkit-coreml)**: [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). These are Argmax's Core ML conversions and quantizations of the upstream models below. They are redistributed here **unmodified** in `Resources/SpeakerModels.bundle`, together with Argmax's per-model license pointers (`README.txt`).
  - **[pyannote/segmentation-3.0](https://huggingface.co/pyannote/segmentation-3.0)**, MIT. Plaquet & Bredin, *Powerset multi-class cross entropy loss for neural speaker diarization* (Interspeech 2023). Bredin, *pyannote.audio 2.1 speaker diarization pipeline: principle, benchmark, and recipe* (Interspeech 2023).
  - **[pyannote/wespeaker-voxceleb-resnet34-LM](https://huggingface.co/pyannote/wespeaker-voxceleb-resnet34-LM)**: WeSpeaker ResNet34-LM trained on VoxCeleb, CC BY 4.0. Wang et al., *Wespeaker: A research and production oriented speaker embedding learning toolkit* (ICASSP 2023).
  - **VBx PLDA** by [BUT Speech@FIT](https://github.com/BUTSpeechFIT/VBx), Apache-2.0 according to its README, shipped in [pyannote/speaker-diarization-community-1](https://huggingface.co/pyannote/speaker-diarization-community-1) (CC BY 4.0). Landini, Profant, Diez & Burget, *Bayesian HMM clustering of x-vector sequences (VBx) in speaker diarization* (Computer Speech & Language, 2022).
- **Apple**: Foundation Models, Speech, Core ML, CryptoKit and the Secure Enclave.

## License

The app's source code doesn't have a license yet, so all rights are reserved by default. The third-party models and packages above remain under their own licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
