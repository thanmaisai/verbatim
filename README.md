# Buddy Notes

An offline meeting notetaker for iPhone. It transcribes as people talk, labels who said what, and writes the summary, decisions and action list on the phone. Nothing said in the room ever leaves it.

## The problem

You walk out of an hour-long meeting. Three people made promises, two dates were agreed, and nobody wrote anything down. The notes should be ready by the time you reach your desk.

Meetings are private, so everything has to happen on the phone, with no network at all. The phone stays in airplane mode, and no cloud model may be used for the transcript, the speaker labels, the summary or the action list. Real meetings are also messy: people interrupt each other, switch between Hindi and English mid-sentence, and sit at different distances from the mic. And a small on-phone model has to turn about 10,000 words into good notes without running out of memory, battery or time.

The notetaker had to:

- Transcribe live, with words on screen within 2 to 3 seconds.
- Tell voices apart and label who said what, including quieter speakers.
- Write a real summary with the main points and every decision, without listing a dropped idea as a decision.
- List every action with its owner and due date, mark anything without an owner as open, and make nothing up.
- Handle Hindi, English and Hinglish.
- Have the notes ready within a minute of stopping.

## What we built

Buddy Notes is a native iOS app (SwiftUI, iOS 26) that runs three models entirely on the iPhone:

- **Whisper large-v3** (WhisperKit, Core ML) transcribes Hindi, English and Hinglish live, with a preview on screen while people talk.
- **SpeakerKit** (pyannote, Core ML) separates the voices during the meeting and again on the full recording when it stops.
- **Apple Foundation Models** writes typed notes: summary, decisions, key points, actions with owner and due date, dropped ideas and open questions.

Around the models, the app gates out silence, keeps one label per person across the meeting, re-listens to gaps where a quiet voice was missed, takes names only from greetings and introductions, and checks every action, owner and date against the transcript. The latest correction wins, and unassigned tasks stay **Open**. Audio and notes are stored only in the app's own folder. After a one-time model download on Wi-Fi, the app works in airplane mode.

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
