# Kidrah

A local macOS assistant that inspects the Chrome form you choose, suggests answers from your profile, or fills the fields it can verify. Its tool trace shows how it maps a field, writes the value, and checks the page again.

## Run the demo

Requires macOS 15 or later, Google Chrome, Node.js 22 or later, and the Xcode Command Line Tools.

1. Run `npm run build` from this directory. This trains the field classifier, builds the Chrome extension, and compiles the animated desktop companion.
2. Install Ollama, then run `npm run model:pull` for the form command model and `npm run model:chat` for multilingual conversation. The downloads go to `.build/ollama-models` and run locally afterward.
3. Run `npm run chrome:stage` to copy the extension out of the Desktop project folder. In Chrome, open `chrome://extensions`, enable **Developer mode**, and choose **Load unpacked**. Press **Command–Shift–G** in the picker and enter `~/Library/Application Support/Kidrah/Chrome Extension`. Pin **Kidrah** from the Chrome extensions menu. After rebuilding, run the staging command again and reload the extension.
4. Double-click **Kidrah.app** in this workspace (or run `npm start`), click the floating Kidrah character to open the panel, and choose **Sample form**. If your default browser is different, open `http://127.0.0.1:43173/demo` in Chrome.
5. Click the Kidrah extension once on the form tab to connect it, then select **Suggest answers** or **Fill form** in the panel. You can also use either command by voice. The active connected tab handles later requests automatically for the same origin. **Fill form** selects India, discovers the newly visible city field, and leaves the start date for you. Expand **Tool trace** to follow the actions. Use the chevron to return to the floating character.

To launch Kidrah from Finder’s **Applications**, run `npm run app:install` after building. The installed app uses the models and settings in this project folder. After building a new version or moving the project, quit the app and run the installation command again.

Kidrah remembers whether the panel was open, its position and selected tab, voice and language settings, wake listening, music detection, the focus duration, and the Chrome form site. After relaunch, choose a window or display again to resume screen sharing.

## Move and interact with Kidrah

- Drag Kidrah while the control panel is collapsed. Drop it near the bottom of a display to sit, near the top edge of a window in the active app to perch, or elsewhere to stand. Perched Kidrah follows that window while the ledge stays available. It remembers its position and can move between displays.
- Move your pointer nearby and Kidrah looks toward it. Right-click the character and choose **Say hello** for a wave and spoken greeting, or **Return to corner** to reset its position. When idle, it can doze off.
- Kidrah reacts to task progress and to changes in the active app. To add reactions to visible English messages such as “upload complete” or “something went wrong,” turn on **Share screen or window** in the panel and choose one window or display in the macOS sharing picker. Kidrah keeps the latest frame of that selection in memory until you stop sharing. Screen questions and reply drafts use local models, with visible text as a fallback when the vision model cannot answer.

## Dance to music

Open Kidrah’s panel and turn on **Dance to music**. Allow macOS **System Audio Recording** if prompted, then collapse the panel and play music. Kidrah puts on headphones and moves with the rhythm once the local sound classifier recognizes music. It takes them off after playback stops. Kidrah listens to system audio for this feature. It does not use the microphone for it or keep audio recordings.

## Wake Kidrah

Click the microphone button in the panel and allow macOS microphone access. The manual language modes also request Speech Recognition access. Collapse the panel, then say **“K”** to wake the animated avatar. Say your next command within eight seconds to continue the conversation. Say **“K, what should I enter?”** or **“K, fill this form”** to queue a form action. Click the avatar anytime to open the panel and see the conversation or type a message. Click Kidrah in Chrome once to connect the current form tab. Kidrah submits no forms.

Try saying or typing **“How are you?”** or **“What are you?”** for a local LLM reply. Recent conversation is kept for follow-up questions until Kidrah closes. Click the waveform button in the panel to preview and choose a male voice. Kidrah saves your choice. The optional `npm run voices:install` command downloads 13 English Kokoro voices for offline synthesis. It requires Python 3.12 and internet access for setup. Male English voices installed in macOS also appear in the picker. Run `npm run voices:natural` once to install Kyutai Pocket TTS and pre-generate ten male audition clips. Pocket TTS voices appear at the top of the picker and use cached model weights for offline replies.

Run `npm run speech:install` once to set up automatic on-device speech recognition. With **Auto** selected, K listens for its name and detects English, Hindi, or mixed Hinglish on each turn. Wake listening starts when Kidrah opens once macOS grants microphone access. Turn it off with the microphone button to keep it off on later launches. The dot on the floating character shows that wake listening is enabled. It turns amber while Kidrah speaks and the microphone is paused.

Say **“K”** and wait for the short chirp, or say **“K”** and your request in one sentence. Press **Option–K** or select **Listen now** in the menu bar to speak without a wake word.

A newly rebuilt ad hoc app can require a fresh macOS microphone grant. If you have an Apple code-signing identity, build with the same `KIDRAH_SIGNING_IDENTITY` across updates to keep a stable macOS app identity.

Kidrah reacts visually as it listens, thinks, speaks, waits for Chrome, completes a task, or needs your help. The character respects the macOS Reduce Motion setting. Spoken replies use the installed macOS voice and include brief summaries of what happened. Use the speaker button to mute them. Choose **Read suggestions aloud** if you want to hear suggested form values.

Kidrah starts a loopback-only Ollama service for the local Qwen model. The model sees what you type or say and generates normal conversation. Form requests use a separate command router to choose Suggest or Fill. Form labels and profile values stay in the browser workflow. The sample form, model inference, and agent loop work locally after setup. The action buttons and a small set of typed commands also work when Ollama is unavailable. Websites can still need internet access to load.

## Notes and timers

Say or type **“Set a timer for five minutes,” “How much time is left?”**, or **“Cancel all timers.”** Timers run while Kidrah is open and announce when they finish. Say **“Take a note: call Priya”** or **“Read my notes.”** Notes are saved locally in `notes.local.json`. The **Notes & timers** button shows your notes and countdowns. These commands work without Ollama.

## Interactive skills

Open **Skills** to start a focus session, manage a checklist, or pick between options. You can also say **“K, focus for twenty five minutes,” “K, add a task: review the brief,”** or **“K, pick between tea or coffee.”** Focus sessions can pause and resume while K is running. The checklist is saved locally between launches. Right-click the floating companion and choose **Boop K** for a wave.

## Chrome commands

Say or type **“Open Gmail in Chrome,” “Open example.com,” “Search for rainy-day recipes,”** or **“Search for calm music on YouTube.”** K opens the destination in Chrome. The YouTube command opens search results.

For forms, connect a Chrome tab once by clicking the extension. A **K** badge marks the connected tab. Keep that tab active when you ask K to fill or suggest answers. Closing the tab, changing its origin, or restarting Chrome clears the connection. To use another tab, click Kidrah there. After updating, reload the extension from `chrome://extensions`.

## Screen questions, chat drafts, and typing

Choose **Share screen or window** and select the window you want K to see. After the first frame arrives, say **“What’s on my screen?”** or **“Who am I messaging?”** The local vision model, installed with `npm run model:vision`, can use both the image and visible text. It can only identify a recipient if the shared chat header is readable.

Right-click the floating character and choose **Take a nap** or **Show me a dance** to see the quilted futon or headphones on demand. Enable **Dance to music** in Settings for automatic beat reactions.

**K’s Droid** is the default voice and plays original whistles with tiny captions, four words at a time. **Pebble**, **Pip**, and spoken voices are available under **Settings → Voice options**.

The same menu and **Skills → Play with K** offer **Tea break**, **Blow bubbles**, **Give K a flower**, and **Boop K**. You can say these commands after the wake name. If the panel is open, it collapses so you can see the animation on your desktop.

Casual phrases also work. Try **“K, break time”** for the mug and cushion, **“K, let’s sleep”** for the futon, or **“K, show me your moves”** for the headphones. You can also say **“K, chai peete hain”** or **“K, सो जाओ।”**

While K is speaking, start talking to interrupt and give your follow-up without repeating the wake name. The microphone stays local and uses macOS voice processing during playback. Click K while he speaks if you want to stop the reply manually.

K walks in on window and desktop Space changes. Turn off **Walk between windows** in **Settings** to keep him in place. Say **“K, come here”** to have him walk toward your pointer. For Chrome’s tab direction signal, stage and reload the latest Kidrah extension after building.

Ask **“Continue this chat”** or click **Draft a reply** with recent messages and the recipient visible. K uses visible outgoing messages as a style reference and shows a draft. You decide whether to copy it or insert it and send it yourself.

For direct typing, open **Settings → Keyboard typing → Open Privacy & Security** and allow the installed Kidrah app under macOS **Accessibility** (called **Device Control and Data Access** on macOS 27.2). If the macOS entry is on while Kidrah reports no access, remove the old entry and add Kidrah from Applications again. Then choose **Test in TextEdit**, click inside the practice document, and use **K → Type pending text** from the menu bar. For voice typing, click an editable text field in the destination app and say **“K, type this: hello.”** Kidrah enters the text without pressing Return. For generated drafts, review the draft and click **Insert in [app]**. Kidrah checks that the original field still has focus.

Keep speech recognition on **Auto** to switch between English, Hindi, and Hinglish in the same conversation. Local Whisper transcribes each utterance and the conversation model matches its reply to that turn. The manual options use macOS on-device speech recognition. Typed prompts also match the language of each turn.

K writes Hindi and Hinglish replies and captions in English letters, like **“Aap kya kar rahe ho?”** You can still speak or type Hindi in Devanagari.

## Use your profile

The sample uses a fictional profile. To try another site, choose **Edit profile** in the panel and save the details you want to use. Check **Use another site**. Leave the address blank to use the HTTPS Chrome tab you approve, or paste a URL to lock the request to that site. Connect the site's Chrome tab using the extension button. The agent handles visible supported controls in the top-level document and preserves existing values. Review the results and submit the form yourself.

## Model and evaluation

- `npm run train` fits a TF-IDF nearest-neighbor classifier from the labeled examples in `agent/examples.json`. It uses words and character trigrams, browser autocomplete hints, and a confidence margin. It can leave a label unresolved when the mapping is ambiguous.
- `npm run eval` checks classifier accuracy and runs five scenarios through the agent loop, including a changing form, a rejected field, and a later edit that invalidates a previously verified field. The label checks are a small development benchmark.
- With the local service running, `node scripts/smoke.mjs` loads the unpacked extension in headless Chrome, calls its toolbar handler inside the extension service worker, and checks the local bridge and resulting form. It uses a separate temporary Chrome profile.

The loop is inspect, map, fill, verify, and inspect again. It reports missing or rejected fields for review. For a multi-page form, advance in Chrome and run it again on the next page. The extension receives profile data from a token-authenticated loopback service for the origin you chose. The demo runs locally without API credentials.

With the model downloaded and Kidrah stopped, run `npm run test:live` (or `npm run test:live -- --with-vision` with Qwen3-VL installed) to check five commands against local Qwen and run the sample form through the command router, local bridge, and headless Chrome. The lightweight classifier is the model trained from project data. Qwen is a pretrained model used for command interpretation. Direct integrations for sending email and messages and controlling music playback are future milestones.

Run `npm run test:mac` to check the wake-name parser and companion dialogue rules and render a preview of the character expressions. Use `npm run test:mac -- --audio` to verify speech synthesis on a Mac with an installed English voice.
