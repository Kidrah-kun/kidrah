![Project banner](docs/showcase/banner.svg)

[![Project checks](https://github.com/Kidrah-kun/kidrah/actions/workflows/checks.yml/badge.svg)](https://github.com/Kidrah-kun/kidrah/actions/workflows/checks.yml)

# Kidrah

[Architecture and decisions](docs/showcase/engineering.md) · [Releases](https://github.com/Kidrah-kun/kidrah/releases)

[60-second command guide](https://github.com/Kidrah-kun/kidrah/releases/download/v0.3.1/Kidrah-guide.mp4) · [Build on macOS](https://github.com/Kidrah-kun/kidrah/releases/latest)

<details><summary>Preview voice controls and character poses</summary>

![Command guide with native character poses](docs/showcase/tour.gif)

</details>

A macOS desktop companion with on-device speech recognition, a 3D character and a Chrome extension for assisted form filling. Speak a request or type it in the panel, then inspect the actions Kidrah took.

## Engineering overview

| Workflow | Where to start |
| --- | --- |
| Capture a request, detect pauses and recognize the wake name | [WakeListener](mac/WakeListener.swift), [VoiceInput](mac/VoiceInput.swift) and [OfflineSpeech](mac/OfflineSpeech.swift) |
| Parse desktop actions and keep dictated text intact | [DesktopCommand](mac/DesktopCommand.swift) and [ScreenCommands](mac/ScreenCommands.swift) |
| Match form labels and verify field updates | [Classifier](agent/model.js), [workflow](agent/run.js) and [Chrome adapter](chrome/fields.js) |
| Animate the desktop character | [Character rig](mac/KidrahRig.swift) |

For a local check without browser setup, run `npm run train` followed by `npm run eval` with Node.js 22 or later. On macOS, `npm run test:mac` also exercises voice capture logic, command routing and character rendering.

[Setup](#run-the-demo) · [Voice input](#wake-kidrah) · [Desktop commands](#desktop-commands) · [Chrome](#chrome-commands) · [Evaluation](#model-and-evaluation)

## Run the demo

Requires macOS 15 or later, Google Chrome, Node.js 22 or later, and the Xcode Command Line Tools.

1. Run `npm run build` from this directory. This trains the field classifier, builds the Chrome extension, and compiles the animated desktop companion.
2. Install Ollama, then run `npm run model:pull` for the form command model and `npm run model:chat` for multilingual conversation. The downloads go to `.build/ollama-models` and run locally afterward.
3. Run `npm run chrome:stage` to copy the extension out of the Desktop project folder. In Chrome, open `chrome://extensions`, enable **Developer mode**, and choose **Load unpacked**. Press **Command–Shift–G** in the picker and enter `~/Library/Application Support/Kidrah/Chrome Extension`. Pin **Kidrah** from the Chrome extensions menu. After rebuilding, run the staging command again and reload the extension.
4. Double-click **Kidrah.app** in this workspace (or run `npm start`), click the floating Kidrah character to open the panel, and choose **Sample form**. If your default browser is different, open `http://127.0.0.1:43173/demo` in Chrome.
5. Click the Kidrah extension once on the sample form tab to connect it, then select **Suggest answers** or **Fill form** in the panel. You can also use either command by voice. The active connected tab handles later requests automatically for the same origin. **Fill form** selects India, discovers the newly visible city field, and leaves the start date for you. Expand **Tool trace** to follow the actions. Use the chevron to return to the floating character.

To launch Kidrah from Finder’s **Applications**, run `npm run app:install` after building. The installed app uses the models and settings in this project folder. After building a new version or moving the project, quit the app and run the installation command again.

Kidrah remembers whether the panel was open, its position and selected tab, voice and language settings, wake listening, music detection, the focus duration, and the Chrome form site. After relaunch, choose a window or display again to resume screen sharing.

## Move and interact with Kidrah

- Drag Kidrah while the control panel is collapsed. Drop it near the bottom of a display to sit, near the top edge of a window in the active app to perch, or elsewhere to stand. Perched Kidrah follows that window while the ledge stays available. It remembers its position and can move between displays.
- Move your pointer nearby and Kidrah looks toward it. Right-click the character and choose **Say hello** for a wave and spoken greeting, or **Return to corner** to reset its position. When idle, it can doze off.
- Kidrah reacts to task progress and to changes in the active app. To add reactions to visible English messages such as “upload complete” or “something went wrong,” turn on **Share screen or window** in the panel and choose one window or display in the macOS sharing picker. Kidrah keeps the latest frame of that selection in memory until you stop sharing. Screen questions and reply drafts use local models, with visible text as a fallback when the vision model cannot answer.

## Dance to music

Open Kidrah’s panel and turn on **Dance to music**. Allow macOS **System Audio Recording** if prompted, then collapse the panel and play music. Kidrah puts on headphones and moves with the rhythm once the local sound classifier recognizes music. It takes them off after playback stops. Kidrah listens to system audio for this feature. It does not use the microphone for it or keep audio recordings.

## Wake Kidrah

Click the microphone button in the panel and allow macOS microphone access. Collapse the panel, then start each spoken request with **“K”**. Say **“K, what should I enter?”** or **“K, fill this form”** to queue a form action. Click the avatar anytime to open the panel and see the conversation or type a message. Click Kidrah in Chrome once to connect the current form tab. Kidrah submits no forms.

Try saying **“K, how are you?”** or typing **“How are you?”** for a local LLM reply. Recent conversation is kept for follow-up questions until Kidrah closes. Click the waveform button in the panel to preview and choose a male voice. Kidrah saves your choice. The optional `npm run voices:install` command downloads 13 English Kokoro voices for offline synthesis. It requires Python 3.12 and internet access for setup. Male English voices installed in macOS also appear in the picker. Run `npm run voices:natural` once to install Kyutai Pocket TTS and pre-generate ten male audition clips. Pocket TTS voices appear at the top of the picker and use cached model weights for offline replies.

Run `npm run speech:install` once to set up automatic on-device speech recognition. K listens and replies in English. With **Auto** selected, Kidrah uses Apple’s on-device English SpeechAnalyzer on supported Macs and local English Whisper as a fallback. Apple’s English language pack may download on first use. Wake listening starts when Kidrah opens once macOS grants microphone access. Turn it off with the microphone button to keep it off on later launches. The badge below the floating robot shows whether the mic is off, waiting for K, checking speech, or paused. **Heard K** confirms that the wake name was recognized. **K wasn’t heard** means a decoder heard speech but missed the wake name.

Say **“K, [request]”** in one utterance, or say **“K”**, wait for **Heard K · speak now**, and start the request within three seconds. Press **Option–K** or select **Listen now** to turn on the microphone. Every spoken request starts with **“K”**, including when using the shortcuts.

Hands-free listening uses a local Silero speech filter to screen out non-speech audio before transcription. Kidrah can end a recognized short command after 250 ms of silence and start opening a supported local app when consecutive partial transcripts agree. Longer requests still get time to finish. Kidrah keeps microphone audio and transcripts on the Mac.

### Microphone selection and hold to talk

Use **Control–Option–K** to hold to talk while the microphone is enabled. The **Microphone** picker defaults to **Automatic · Avoid Bluetooth**. It follows a non-Bluetooth default mic or uses the built-in mic or a USB mic. If only a Bluetooth mic is available, select it explicitly. Using a headset mic can lower playback quality and volume. Kidrah leaves the system input, output and volume settings alone during capture.

For an idle mic between requests, enable **Hold to talk only** with listening turned on. Hold **Control–Option–K**, say “K” and your request together, then release. Turn this setting off to resume hands-free listening.

**Parakeet (EN)** is an optional local English speech mode. Run `npm run speech:parakeet` on Apple Silicon once to download its Python dependencies and the 2.47 GB model, then choose **Parakeet (EN)** in the speech picker. Inference uses a warm, offline worker, receives audio over a local process pipe, and falls back to local Whisper when the worker cannot decode.

A newly rebuilt ad hoc app can require a fresh macOS microphone grant. If you have an Apple code-signing identity, build with the same `KIDRAH_SIGNING_IDENTITY` across updates to keep a stable macOS app identity.

Kidrah reacts visually as it listens, thinks, speaks, waits for Chrome, completes a task, or needs your help. K is the cream and mint robot with a striped scarf. The 3D model moves its joints to walk, dance, reach, and lift its coffee mug. Headphones appear during music and K curls up under a quilt during naps. Turn on **Settings → Appearance → Unhinged mode**, or say **“K, unhinged mode”**, for the devil costume. Say **“K, normal mode”** to switch back. The character respects the macOS Reduce Motion setting. Spoken replies use the installed macOS voice and include brief summaries of what happened. Use the speaker button to mute them. Choose **Read suggestions aloud** if you want to hear suggested form values.

Kidrah starts a loopback-only Ollama service for the local Qwen model. The model sees what you type or say and generates normal conversation. Form requests use a separate command router to choose Suggest or Fill. Form labels and profile values stay in the browser workflow. The sample form, model inference, and agent loop work locally after setup. The action buttons and a small set of typed commands also work when Ollama is unavailable. Websites can still need internet access to load.

## Desktop commands

Say **“K, open Calculator,” “K, open my downloads,” “K, scroll down a lot,” “K, set volume to 35%,”** or **“K, take a screenshot.”** With the destination app in front, try **“K, select all,” “K, undo,” “K, new window,”** or **“K, click Equals”** in Calculator. Accessibility enables window and keyboard controls. Screen Recording enables screenshots, saved in `~/Library/Application Support/Kidrah/Screenshots`. macOS may ask for Automation access for appearance and app playback controls.

Say **“K, play Nights by Frank Ocean”** to try a matching local file and then stream it if you enabled **Settings → Desktop access → Allow music streaming**. Specify **“on YouTube”**, **“on Spotify”**, or **“on Apple Music”** to choose the destination. Kidrah opens a YouTube watch page when it finds a unique match. Spotify can search through its desktop app, and your optional developer credentials enable exact catalog lookup. Apple Music searches your Music library. The streaming setting leaves other external actions restricted and sends only music search terms to the selected service. Voice recognition stays on the Mac.

Say **“K, pause music”** or **“K, unpause”** to control an open player. Use **“K, pause Spotify”** or **“K, unpause YouTube”** to choose the player directly. macOS may ask for Automation or Accessibility access. These controls can work with **Allow music streaming** off because they operate on playback that is already open.

Say **“K, open Kidrah Music”** to find the local music folder. Put audio files there and say **“K, play [file name without its extension],” “K, pause,”** or **“K, next track.”** This player reads local files. Say **“K, type this: buy milk”** to save a private draft, then **“K, open my draft”** to locate it in Finder. Kidrah replaces that draft on the next dictation. Notes, checklists, and any profile you edit from Kidrah also use the app’s local data folder. Existing project copies are left in place during migration.

Simple desktop commands run without a model call. The existing local Ollama model can match a few flexible phrases to fixed scroll, volume, and playback actions. A compound request such as **“K, open Finder and then open downloads”** runs in order. Supported local apps can open early when consecutive partial transcriptions agree.

The app starts in **local-only mode** every time. It limits form tools to the local sample and keeps dictation and drafts inside Kidrah. You can explicitly enable **Allow external destinations** for the session to use web navigation, browser and external-app controls, real Chrome forms, or typing into other apps. Those destinations may send their own network requests. Speech, model inference, and screen analysis still use the device. Kidrah’s direct integrations run through the destination app. Spotify catalog requests use Spotify’s own API with your credentials. Kidrah does not use Alfred’s decision service or other hosted transcription or voice services. Form submission remains manual. Local-only mode controls Kidrah’s own actions rather than the Mac’s network connection.

### App integrations

Enable **Settings → Desktop access → Allow external destinations** for the session. Use the exact contact, channel, tab, or item name. macOS may prompt for Accessibility or Automation access the first time you use an integration.

- **Messages and WhatsApp.** “Open my chat with Alex on WhatsApp” or “Send to Alex on Messages saying I’ll be there at six.” For Messages, use a unique existing chat, full participant name, email address, or international phone number. For WhatsApp, delivery by voice uses an exact visible chat name, a verified chat header, and an empty verified compose field. “Send the draft to Alex on WhatsApp” verifies the recipient and submits the existing compose text. Check the conversation before retrying if Kidrah cannot confirm the send.
- **Discord.** “Mute me on Discord,” “deafen me on Discord,” “join General voice on Discord,” or “leave the Discord call.” Channel joins require one exact voice-channel control and a visible connection status. Discord’s accessibility labels vary with build and language.
- **Browser tabs and YouTube.** “Switch to the YouTube tab,” “close the YouTube tab,” “open YouTube channel [name],” and “open the Shorts tab” on a channel. Named tab closing requires a unique match across supported browsers. When Kidrah cannot verify a channel locally, it leaves YouTube’s channel search results open. Page scripting may need browser-specific permission.
- **Spotify.** “Search Spotify for Daniel Caesar,” “pause Spotify,” or “play Nights by Frank Ocean on Spotify.” Direct searches and basic playback use the app. Exact catalog playback requires your own Spotify developer app and the Spotify account and API access that app needs. Create `~/Library/Application Support/Kidrah/spotify.local.json` with `{"clientID":"…","clientSecret":"…"}` and owner-only permissions (`chmod 600`). Kidrah accepts exact track, album, artist, and playlist results. It sends the search terms and developer authentication only to Spotify’s API hosts.
- **Notion and Arc.** “Open Notion page Study Guide,” “open Notion database Projects,” or “switch to Arc space Design.” Notion needs a compatible local desktop cache with the requested page. Arc resolves an exact space name in the front window.
- **Claude Code in Ghostty.** “Tell my Claude Code instance in Work to run the tests.” Kidrah looks for one Ghostty tab titled **Claude Code…** whose focused pane is in that working directory, then places the prompt there. Review and submit it in Ghostty. Once submitted, Claude Code handles the prompt using its own provider configuration.

To inspect the built-in plan without opening the app or performing the command:

```sh
.build/Kidrah.app/Contents/MacOS/Kidrah --text "open Finder and then open downloads" --dry-run
```

## Notes and timers

Say or type **“Set a timer for five minutes,” “How much time is left?”**, or **“Cancel all timers.”** Timers run while Kidrah is open and announce when they finish. Say **“Take a note: call Priya”** or **“Read my notes.”** Notes are saved locally in `notes.local.json`. The **Notes & timers** button shows your notes and countdowns. These commands work without Ollama.

## Interactive skills

Open **Skills** to start a focus session, manage a checklist, or pick between options. You can also say **“K, focus for twenty five minutes,” “K, add a task: review the brief,”** or **“K, pick between tea or coffee.”** Focus sessions can pause and resume while K is running. The checklist is saved locally between launches. Right-click the floating companion and choose **Boop K** for a wave.

## Chrome commands

Say or type **“Open Gmail in Chrome,” “Open example.com,” “Search for rainy-day recipes,”** or **“Search for calm music on YouTube.”** K opens the destination in Chrome. The YouTube command opens search results.

For forms, connect a Chrome tab once by clicking the extension. A **K** badge marks the connected tab. Keep that tab active when you ask K to fill or suggest answers. Closing the tab, changing its origin, or restarting Chrome clears the connection. To use another tab, click Kidrah there. After updating, reload the extension from `chrome://extensions`.

## Screen questions, chat drafts, and typing

Choose **Share screen or window** and select the window you want K to see. After the first frame arrives, say **“What’s on my screen?”** or **“Who am I messaging?”** The local vision model, installed with `npm run model:vision`, can use both the image and visible text. It can only identify a recipient if the shared chat header is readable.

Ask **“Continue this chat”** or click **Draft a reply** with recent messages and the recipient visible. K uses visible outgoing messages as a style reference and shows a draft. You decide whether to copy it or insert it and send it yourself.

For direct typing into another app, enable **Allow external destinations** for the session, then open **Settings → Keyboard typing → Open Privacy & Security** and allow the installed Kidrah app under macOS **Accessibility** (called **Device Control and Data Access** on macOS 27.2). If the macOS entry is on while Kidrah reports no access, remove the old entry and add Kidrah from Applications again. Then choose **Test in TextEdit**, click inside the practice document, and use **K → Type pending text** from the menu bar. For voice typing, click an editable text field in the destination app and say **“K, type this: hello.”** Kidrah enters the text without pressing Return. For generated drafts, review the draft and click **Insert in [app]**. Kidrah checks that the original field still has focus.

## Character actions and spoken replies

Right-click the floating character and choose **Take a nap** or **Show me a dance** to see the quilted futon or headphones on demand. Enable **Dance to music** in Settings for automatic beat reactions.

**K’s Droid** is the default voice and plays original whistles with tiny captions, four words at a time. **Pebble**, **Pip**, and spoken voices are available under **Settings → Voice options**.

The same menu and **Skills → Play with K** offer **Tea break**, **Blow bubbles**, **Give K a flower**, and **Boop K**. You can say these commands after the wake name. If the panel is open, it collapses so you can see the animation on your desktop.

Casual phrases also work. Try **“K, break time”** to watch K lift a coffee mug and take a sip, **“K, let’s sleep”** for a nap, or **“K, show me your moves”** for a dance.

The microphone pauses while K speaks. Click K to stop the reply, then start your next request with **“K”**.

K walks in on window and desktop Space changes. Turn off **Walk between windows** in **Settings** to keep him in place. Say **“K, come here”** to have him walk toward your pointer. For Chrome’s tab direction signal, stage and reload the latest Kidrah extension after building.

## Use your profile

The sample uses a fictional profile. To try another site, choose **Edit profile** in the panel and save the details you want to use. Check **Use another site**. Leave the address blank to use the HTTPS Chrome tab you approve, or paste a URL to lock the request to that site. Connect the site's Chrome tab using the extension button. The agent handles visible supported controls in the top-level document and preserves existing values. Review the results and submit the form yourself.

## Model and evaluation

- `npm run train` fits a TF-IDF nearest-neighbor classifier from the labeled examples in `agent/examples.json`. It uses words and character trigrams, browser autocomplete hints, and a confidence margin. It can leave a label unresolved when the mapping is ambiguous.
- `npm run eval` checks classifier accuracy and runs five scenarios through the agent loop, including a changing form, a rejected field, and a later edit that invalidates a previously verified field. The label checks are a small development benchmark.
- With the local service running, `node scripts/smoke.mjs` loads the unpacked extension in headless Chrome, calls its toolbar handler inside the extension service worker, and checks the local bridge and resulting form. It uses a separate temporary Chrome profile.

The loop is inspect, map, fill, verify, and inspect again. It reports missing or rejected fields for review. For a multi-page form, advance in Chrome and run it again on the next page. The extension receives profile data from a token-authenticated loopback service for the origin you chose. The demo runs locally without API credentials.

With the model downloaded and Kidrah stopped, run `npm run test:live` (or `npm run test:live -- --with-vision` with Qwen3-VL installed) to check five commands against local Qwen and run the sample form through the command router, local bridge, and headless Chrome. The lightweight classifier is the model trained from project data. Qwen is a pretrained model used for command interpretation. Direct email sending remains outside the current integration.

Run `npm run test:mac` to check the wake-name parser and companion dialogue rules and render a preview of the character expressions. Use `npm run test:mac -- --audio` to verify speech synthesis on a Mac with an installed English voice.

## Conversation controls in 0.3.0

Turn off **Use recent chat as context** to omit prior messages from model requests. The latest exchange stays visible. **Clear chat and draft** clears panel history and pending typing. Saved notes, checklists, current activity and microphone status are separate. Hold Control–Option–K while listening to interrupt speech before recording a new request.

Add pure offline responses in LocalResponseSkills in mac/QuickTools.swift and test both matching and nonmatching dictation in scripts/evaluate-quick-tools.swift. Commands that perform actions should stay in their permission-aware routers.

The local evaluation matched 25 of 25 spoken transcript fixtures, with 11 µs p95 over 1,000 parser calls on the development Mac. This excludes microphone capture and recognition. Run npm run test:mac to repeat. A real-room speech accuracy study is still needed.

For a local audio regression check, run `npm run test:mac` and then `bash scripts/test-offline-clips.sh` with the offline Whisper and Silero models, ffmpeg and macOS Samantha installed. It generates six synthetic clips in a temporary directory. It tests a standalone wake word, two commands and three non-commands. This measures recognition on generated speech only. It never opens a microphone or executes the requested actions.
