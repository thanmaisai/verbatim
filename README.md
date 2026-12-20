# Buddy Notes

An offline meeting notetaker for iPhone. It transcribes as people talk, labels who said what, and writes the summary, decisions and action list on the phone. Nothing leaves the device: no cloud model is used for transcription, speaker labels, the summary or the actions, and the app runs with airplane mode on.

## Demo video

Recorded on an iPhone in airplane mode with Wi-Fi off. Words appear as people talk, speakers are labelled, and the summary and action list are written on the phone when the meeting stops.

![Buddy Notes demo: offline transcription, speaker labels, summary and actions on the iPhone](docs/media/buddy-notes-demo.mp4)

[Download or open the demo video](docs/media/buddy-notes-demo.mp4)

## Architecture

Every step and every model runs inside the iPhone. Nothing is sent to a server.

<p align="center">
  <a href=".archify/architecture-buddy-notes-20261219-155152/buddy-notes-dark.svg">
    <img src=".archify/architecture-buddy-notes-20261219-155152/buddy-notes-dark.svg" alt="Buddy Notes architecture: mic capture, speech gate, Whisper large-v3, SpeakerKit, voice timeline, gap recovery, speaker assignment, Apple Foundation Models, note checks and the notes screen, all inside the iPhone in airplane mode" width="900">
  </a>
</p>

[Open the architecture diagram at full size](.archify/architecture-buddy-notes-20261219-155152/buddy-notes-dark.svg)

## Screenshots

| Airplane mode | Ready offline | Live transcript | Notes on the phone |
|---|---|---|---|
| ![Airplane mode on, Wi-Fi off](docs/media/screenshots/01-airplane-mode.jpg) | ![Offline badge and Ready offline](docs/media/screenshots/02-ready-offline.jpg) | ![Words appear as people talk, with speaker labels](docs/media/screenshots/03-live-transcript.jpg) | ![Writing summary on this phone, nothing uploaded](docs/media/screenshots/04-on-device-processing.jpg) |

| Who said what | Summary and decisions | Actions with owners | Dropped ideas |
|---|---|---|---|
| ![Speaker-labelled transcript in Hindi, English and Hinglish](docs/media/screenshots/05-speaker-transcript.jpg) | ![Overview and decisions](docs/media/screenshots/06-summary-decisions.jpg) | ![To-do items with owner and due date, unassigned items marked Open](docs/media/screenshots/07-actions-owners-open.jpg) | ![Raised, then dropped, and open questions](docs/media/screenshots/08-dropped-ideas.jpg) |

## How the pipeline works


Three on-device models do the work. Everything else checks, aligns or stores their output.

| Step | What runs | Why it is there |
|---|---|---|
| 1. Mic capture | `AVAudioEngine` with `AVAudioConverter`, 16 kHz mono | Whisper and SpeakerKit both expect 16 kHz. The tap is rebuilt when the mic changes (iPhone, AirPods, glasses over Bluetooth), so recording continues. |
| 2. Speech gate | 50 ms energy frames, cut at a pause between 4 and 12 s | Whisper never decodes silence, so it does not invent phrases, and text is locked in at natural pauses instead of mid-word. |
| 3. **Whisper large-v3** (model 1) | WhisperKit on Core ML, 626 MB, CPU and GPU | Speech to text. A preview pass every 150 ms puts words on screen while people talk; a commit pass adds word timestamps. It detects Hindi or English per window and retries in the other language if a window comes back empty, so Hinglish works. |
| Local tokenizer | `whisper-large-v3` tokenizer loaded from disk | WhisperKit's default loader falls back to the Hugging Face Hub on a local parse error. Injecting the tokenizer keeps loading offline. |
| 4. **SpeakerKit** (model 2) | pyannote on Core ML | Who spoke when. Live, it runs on a rolling 45 s window about every 10 s of speech. At stop, it runs on the full saved recording. |
| 5. Voice timeline | Match clusters by shared speaking time | SpeakerKit numbers its clusters afresh on each run. Matching by airtime, plus short voice samples held in memory, keeps one label per person for the whole meeting. |
| 6. Gap recovery | Whisper re-decodes up to two gaps of 1.6 s or more | Where SpeakerKit heard speech but Whisper wrote nothing, usually a quiet or distant voice. It never replaces words or dates already transcribed. |
| 7. Who said what | Word overlap, names from greetings and introductions | Each word goes to the voice that talks most during it. A name is used only when someone is greeted or introduces themselves; otherwise the line stays "Speaker N". |
| 8. **Apple Foundation Models** (model 3) | On-device language model with guided generation (`@Generable`) | Fills a typed notes schema: title, summary, key points, decisions, actions, dropped ideas and open questions. Long meetings are split into chunks of about 4,800 bytes and merged in order, so an hour of talk fits in memory. |
| 9. Note checks | Rules over the model output | The latest correction wins for each date, owners and dates must appear in the transcript, dropped ideas never become actions, and tasks without an owner are listed as Open. |
| 10. Notes screen | Summary, Actions, Transcript | **Listen** plays the source audio for any transcript line or action. |

The recording and notes stay in the app's Documents container with backup exclusion. Models are downloaded once on Wi-Fi and then load from disk only.

## Build

Open `Lenskart.xcodeproj` in Xcode. Build the Lenskart scheme for an iPhone with iOS 26 or later. Summaries and actions require Apple Intelligence enabled with its on-device model available. The project uses Swift Package Manager. Regenerate the project with `xcodegen generate` after editing `project.yml`.

## Before the meeting

1. With Wi-Fi available, use **Install or repair models** if shown. Wait for **Ready offline**. This checks Whisper, the local tokenizer, SpeakerKit and Apple's notes model.
2. Make a short recording to grant microphone access. Confirm that the mic shown is the one you intend to use. Check quiet voices from their actual seats.
3. Switch to airplane mode, turn Wi-Fi off and check the network badge. If using glasses, confirm the Bluetooth audio route on the recording screen. Keep the app open after setup to avoid another cold start.
4. Tap the red mic. Start speaking when **Listening on this phone** appears. Tap the red square to finish. The transcript is saved before notes generation.

## Demo rehearsal

Three people can use these cues for a short check, or discuss each choice for a minute to fill five minutes.

- Asha asks whether to run the pilot in Delhi or Mumbai.
- Rohan says “Delhi mein team ready hai, so let’s start there.” He proposes a TV ad.
- Meera rejects the ad on cost and suggests email.
- Asha confirms a Delhi launch on 20 January. Rohan agrees to send the invite list by 12 January.
- Meera says “Main email draft karungi and I’ll share it by 14 January.”
- A judge changes the list deadline. Rohan confirms 13 January instead of 12 January.
- Meera says “Someone should check the signup link. We haven’t picked an owner.”

Check the three speaker labels, the launch decision, both current deadlines, the unassigned link check and the dropped ad. Open each action’s source and compare it with the transcript. Rename speakers from the meeting menu. Automatic names are inferred from direct greetings and self-introductions during the meeting. For example, say “Hey Rohan, can you send the list?” and let Rohan answer. A later greeting can fill in earlier turns. A third person's interruption or a misheard name can mislead the app. Use **Rename speakers** to correct it. **Detect speaker names** rechecks an older saved transcript and keeps existing names.

## Checking what was said

Use **Listen** on a transcript line or inside an action’s **Source** to hear that part of the meeting. Playback uses the continuous 16 kHz track. Press and hold a transcript line and choose **Correct transcript** to fix misheard words and rewrite the summary and actions. Rewriting replaces the action list and resets checkmarks.

Buddy Notes automatically keeps original mic audio for offline recovery unless you previously disabled it. A separate source file is saved when the input format differs from the continuous track. At 48 kHz mono Float32 this adds roughly 690 MB per hour to the 230 MB speech track. The source is what iOS delivers, including any device or voice processing. Changing mics starts a new source file. Both recordings are local and are removed together when deleting a meeting.

After speaker separation the app checks up to two gaps of at least 1.6 seconds inside speech, avoiding known overlaps. It retries up to ten seconds per gap with Whisper, preferring the source recording, and starts no further retries after eight seconds. A running decode can take longer. Accepted lines are marked **Recovered from audio**. The retry can miss speech or pick up bystanders. It does not automatically replace a wrong word or date. The notes model receives the resulting text.

## How it works

Whisper receives local 16 kHz audio and produces previews while people speak. Committed phrases request word timing. SpeakerKit checks a rolling 45-second window of audio after about every 10 seconds of committed speech. The app matches voice clusters by shared speaking time and short examples held in memory, then checks the full recording when you stop. The names belong to this meeting alone. The app assigns words by overlap and uses a numbered speaker label when the name is unknown. Apple's on-device Foundation Models framework generates structured notes. Long inputs are split and merged in order.

The recording, transcript and notes are in the app's Documents container. Deleting a meeting removes its audio file. The app requests backup exclusion for audio and notes. Normal startup loads cached files only. Model installation needs a connection before the demo.

The test target covers buffer gating, speaker assignment, long transcript chunking and checks on generated actions. Measure latency, accuracy, memory and thermal behavior on the target phone with realistic audio. Synthetic clips and simulator results cannot establish live room accuracy.
