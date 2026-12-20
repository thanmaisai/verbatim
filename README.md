# Buddy Notes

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

## How it works

Whisper receives local 16 kHz audio and produces previews while people speak. Committed phrases request word timing. SpeakerKit checks a rolling 45-second window of audio after about every 10 seconds of committed speech. The app matches voice clusters by shared speaking time and short examples held in memory, then checks the full recording when you stop. The names belong to this meeting alone. The app assigns words by overlap and uses a numbered speaker label when the name is unknown. Apple's on-device Foundation Models framework generates structured notes. Long inputs are split and merged in order.

The recording, transcript and notes are in the app's Documents container. Deleting a meeting removes its audio file. The app requests backup exclusion for audio and notes. Normal startup loads cached files only. Model installation needs a connection before the demo.

The test target covers buffer gating, speaker assignment, long transcript chunking and checks on generated actions. Measure latency, accuracy, memory and thermal behavior on the target phone with realistic audio. Synthetic clips and simulator results cannot establish live room accuracy.
