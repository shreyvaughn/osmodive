# Voice: connect a speech-to-speech model

OsmoDive's own voice is the default: speech becomes text on your Mac (NVIDIA Parakeet or Apple's speech recognition), your chosen AI plans, and OsmoDive speaks its own short answers in hands-free, in the voice chosen under [Spoken replies](#spoken-replies).

You can instead connect a speech-to-speech model with your own key:

| Choice | What you need | Cost | State |
|---|---|---|---|
| Gemini Live | A Gemini API key from Google AI Studio | Google bills you | Beta, not tested with a real account |
| ElevenLabs Agents | An ElevenLabs agent with OsmoDive's four client tools (below). An API key unless the agent is public | ElevenLabs bills you, plus the agent's language model | Beta, not tested with a real account |
| OpenAI Realtime | An OpenAI API key | OpenAI bills you | Beta, not tested with a real account |

Pick it in the OsmoDive window under "Voice", paste the key and press Save. Then press "Start talking", or double-tap right Option. Double-tap again to end. Holding right Option still uses OsmoDive's own speech, and the connected model does not hear you while you hold it. Switching on hands-free ends the conversation, since both need the microphone.

## What the model can do

The model never clicks or types by itself. It has four tools, and OsmoDive runs each one on your Mac:

| Tool | Argument | What OsmoDive does |
|---|---|---|
| `do` | `request` (text) | Starts the request as if you had said it: the same plan with your chosen AI, the same step language and the same safety checks and questions. Returns how it ended, or after 12 seconds that it is still working. When a long one ends, the model gets a short update with only its number and whether it finished. |
| `read_screen` | none | Returns the app in front, the names of up to 60 visible controls and up to 80 lines of visible text, marked as untrusted screen text. This text goes to the provider. Password fields and password apps (such as 1Password and Keychain Access) are left out, and OsmoDive shows a note each time. |
| `status` | none | Returns the running requests and any question that waits for your Yes. |
| `stop` | none | Stops the requests the voice model started. Your own requests keep running; you stop those yourself. |

## Safety

Every request runs through `Safety.swift` exactly as before. On top of that (`Sources/DiveCore/VoiceTools.swift`, `VoiceGate`):

- **Your words, not the model's.** Some rules ask whether you named something: an app it opens, a web address, a window, a terminal. For requests from a voice model, these rules read what you said, as the provider wrote it down. A model that read an address on a web page cannot open it unless you said it. Voice-model requests always ask before risky steps, even with "Never ask" on, so one that names an app or window you did not say asks first. They never type, open or search an email address, phone number or web address you did not say. It must match what you said whole, so a number inside a longer one you said does not count. Their web searches must use your words, they never paste or accept a suggestion with Tab, and the Send question lists every address and number they typed.
- **Your latest words only.** Each `do` must come from what you said last, written down by the provider and at most 30 seconds old. Every word in it outside a short safe list of verbs (open, show, search, play, read and similar) must be one you said, in any form ("emails" counts for "email"), so "open my cart" never becomes "open my cart checkout" and "delete this draft" never becomes "delete all drafts". When you say "don't" or "never", every word it covers up to the end of that part of the sentence (through "or" lists, as in "don't send or delete it") counts only where the request negates it too. Email, text, message, DM, post and tweet count as verbs. OsmoDive waits up to 1.5 seconds for that text. Your words back at most three requests, and only the first may be reworded. A question, or a request to read the screen, never starts an action. After a screen read, an update, a reply that quotes the screen, or the model's spoken answer, the model needs new words from you.
- **Addresses are read strictly.** Any word with an @ is an email address and any dotted name is a web address, whatever its letters or ending (.club, .zip, .рф). Invisible characters such as zero-width spaces are taken out first, an address-like word whose typed text holds an invisible character is refused, since the typed text is what reaches the app, and an address that mixes scripts, such as Latin with a Cyrillic letter, never counts as one you said. "At" makes an email address only after "email", as in "email sam at acme dot com".
- **Only you stop or change your work.** A voice request that says stop, cancel, "actually" or "instead" is refused. The model stops only its own requests, with the `stop` tool.
- **Screen reads are limited.** `read_screen` also needs your fresh words, and runs at most twice per thing you say and six times a minute.
- **Questions need your click.** While OsmoDive waits for a Yes, `do` is refused, and "yes", "go ahead" and the like are never passed on as a request. You click Yes or No.
- **At most three requests at once**, as with your own voice. A request is one plain line of at most 600 characters.
- Any click or key press by you still stops everything.

**How far the transcript is trusted.** These checks compare the model's request with the provider's written transcript of your speech. That transcript is the provider's, not OsmoDive's: OsmoDive cannot hear the audio itself. A transcript can be wrong, and the provider writes down any voice near the microphone, so a video or another person can be taken as you. The checks stop a model that acts on its own or on words it read on screen. They do not prove that you said the words. That is why voice requests always ask before risky steps, and why you answer with a click, never by voice.

## What leaves your Mac

While a conversation is on, your microphone sound goes to that provider. So do the requests the model passes on and, when the model calls `read_screen`, the app in front, its control names and its visible text. The provider bills you for it under your own account and terms. The provider hears everything near the microphone, so other audio in the room, such as a video or another person, can be heard as you and written down as your words. OsmoDive keeps nothing of the conversation on disk. Everything in "What leaves your Mac" in the README still goes to your chosen AI as well, since OsmoDive plans each request with it.

## Setup per provider

**Gemini Live.** Get a key in [Google AI Studio](https://aistudio.google.com). The default model is `gemini-live-1`. OsmoDive asks for spoken replies and a transcript of your words. Google's Live API takes the key in the address (`?key=`), as its WebSocket docs say. The documents name no header for it. OsmoDive never shows or logs that address, and connection errors are cut down so the key cannot appear in them.

**OpenAI Realtime.** Use an API key from your OpenAI account. The default model is `gpt-realtime-2.1`. An OpenAI key you saved for "API key" under "AI model" is the same key and is reused, because keys are saved per server. Your words are written down with `gpt-realtime-whisper`, a model the client events reference names for `session.audio.input.transcription.model`.

**ElevenLabs Agents.** Tools for ElevenLabs agents live in the agent, so set it up once in the ElevenLabs dashboard:

1. Create an agent. Set its audio formats to PCM (the default). OsmoDive cannot play u-law.
2. Add four tools of type **Client**, each with **Wait for response** on: `do` with one required string parameter `request`, then `read_screen`, `status` and `stop` with none. Names are case sensitive.
3. Paste the rules from `VoiceTools.instructions` into the agent's prompt, or let OsmoDive send them as context when the conversation starts (it does).
4. Copy the agent ID into OsmoDive. For a private agent, also paste an API key. OsmoDive then asks ElevenLabs for a signed address that is good for 15 minutes.

## Spoken replies

OsmoDive's own short answers are spoken by the voice chosen under Listening > Spoken replies. This is separate from a connected conversation, which always speaks in its provider's voice.

| Voice | Where the text goes | Notes |
|---|---|---|
| Mac voice (default) | Stays on this Mac | Automatic picks the best installed voice for the speech language: Personal Voice only when chosen, then Premium, Enhanced, Basic, the exact locale first. Joke voices, Eloquence voices and Siri voices (which apps cannot use) are hidden. |
| ElevenLabs | ElevenLabs | `POST https://api.elevenlabs.io/v1/text-to-speech/{voice_id}/stream?output_format=pcm_24000` with `xi-api-key`, model `eleven_flash_v2_5`. Voices from `GET /v2/voices?page_size=100`, or paste a voice ID. Same keychain key as the ElevenLabs connector. Speed is applied on this Mac, so your voice settings at ElevenLabs stay as they are. |
| Own server | That server; stays on this Mac at localhost | `POST {address}/audio/speech` with `model`, `input`, `voice`, `response_format: "pcm"` (24 kHz, 16-bit, mono) and `speed`. Optional Bearer key, saved under the server's host. Voices from `GET {address}/audio/voices`. Kokoro-FastAPI: `http://localhost:8880/v1`, model `kokoro`, voice `af_heart`. OpenRouter: `https://openrouter.ai/api/v1`. |

OpenAI itself is not offered as a speech voice: its speech endpoint is due to shut down on 2027-01-06.

- Sound plays as it streams, so the first words come early. Two replies wait for each other. A server that redirects to another server is refused, and the Mac voice speaks. In hands-free you can talk over a reply: OsmoDive knows what it is saying, so it takes its own words out of what the microphone heard, goes quiet and does what you asked. This also works when echo cancelling fails, as it does with some virtual microphones. A single short word over a loud reply may be lost, so use a few words or press Escape. While a request still runs, any key or "stop" silences the reply and cancels the request.
- Any failure, or no sound within 4 seconds, says the line with the Mac voice and shows the reason in the settings.
- Talk while it works (off by default): fixed lines at 1.5, 12 and 30 seconds after the end of talk, only while one request runs. The first is skipped when the request has already acted. In hands-free, words without OsmoDive's name get no line until the AI has taken them as a request. The rules are `ProgressLine` in DiveCore.
- Replies are cut at about 600 characters. The text and keys are never logged, and keys are taken out of error lines.
- Private mode: a cloud voice gives way to the Mac voice. A server at localhost still speaks.

Built in `Sources/DiveCore/SpokenReplies.swift` (settings, voice ranking, requests, answer checks, PCM reading; unit tested), `Sources/Dive/Speech/Speaker.swift` (playback with `AVSpeechSynthesizer` or `AVAudioEngine`) and `Sources/Dive/Speech/SpokenRepliesSettings.swift`. No paid call has been made: ElevenLabs and OpenRouter speech are untested with a real account.

## Limits

- Gemini Live ends audio-only sessions after about 15 minutes, and after 2 minutes with no sound at all. Start talking again after that.
- Without echo cancelling (some microphones), the microphone pauses while the model speaks, so you cannot talk over it.
- If another app starts recording, hands-free lets go of the microphone, but a voice conversation does not yet.
- The time from the end of your sentence to the first click has not been measured with any provider. None of them publishes a figure for tool calls.

## How it is built

- `Sources/DiveCore/VoiceConnector.swift`: providers, addresses, and the messages of each realtime API (`VoiceCodec`). No network or audio, so it is unit tested.
- `Sources/DiveCore/VoiceTools.swift`: the four tools, the model's instructions and `VoiceGate`.
- `Sources/Dive/Speech/VoiceLink.swift`: the WebSocket, the microphone and playback on one `AVAudioEngine` with voice processing (echo cancelling, as hands-free uses), and the tool calls.
- `Sources/Dive/Speech/VoiceSettings.swift`: the "Voice" setting.
- Keys are saved in the macOS keychain under the provider's server name, like other API keys.

Tests: `swift test` covers addresses, message shapes for all three providers, sound conversion and every gate rule. No live call has been made with any provider: nothing in this feature has been tested with a real account or a real microphone yet.

## Sources

Checked on 2026-12-21.

- OpenAI Realtime over WebSocket (URL, model parameter, Authorization header): https://developers.openai.com/api/docs/guides/realtime-websocket
- OpenAI Realtime conversations (session.update audio format and turn detection, `input_audio_buffer.append`, `response.output_audio.delta`, `input_audio_buffer.speech_started`, function calls and `function_call_output`): https://developers.openai.com/api/docs/guides/realtime-conversations
- OpenAI Realtime client events (transcription model names, `response.cancel`, field rules): https://developers.openai.com/api/reference/resources/realtime/client-events
- OpenAI transcription event `conversation.item.input_audio_transcription.completed`: https://developers.openai.com/api/docs/guides/realtime-transcription
- `gpt-realtime-2.1` model page: https://developers.openai.com/api/docs/models/gpt-realtime-2.1
- Gemini Live over WebSocket (endpoint, `key` parameter, setup, `realtimeInput.audio` at 16 kHz, `serverContent`, `toolCall` and `toolResponse`, 120 second idle close): https://aistudio.google.com/docs/live-api/get-started-websocket.md.txt
- Gemini Live authentication over raw WebSocket (API key as the `key` query parameter, ephemeral tokens as `access_token`): https://ai.google.dev/gemini-api/docs/live-api/get-started-websocket
- Gemini Live API reference (setup fields, `inputAudioTranscription`, `toolCallCancellation`, `goAway`): https://aistudio.google.com/api-reference/live
- Gemini Live tool use (function declarations, responses by id, `gemini-live-1`): https://aistudio.google.com/docs/live-api/tools.md.txt
- Gemini Live session limits: https://firebase.google.com/docs/ai-logic/live-api/limits-and-specs
- ElevenLabs Agents WebSocket (all client and server messages): https://elevenlabs.io/docs/eleven-agents/api-reference/eleven-agents/websocket
- ElevenLabs client tools (Client type, Wait for response, case-sensitive names): https://elevenlabs.io/docs/eleven-agents/customization/tools/client-tools.md
- ElevenLabs streaming text to speech and voice list: https://elevenlabs.io/docs/api-reference/text-to-speech/stream and https://elevenlabs.io/docs/api-reference/voices/search
- Kokoro-FastAPI (OpenAI speech format, `/v1/audio/voices`): https://github.com/remsky/Kokoro-FastAPI
- ElevenLabs signed URLs (`get-signed-url`, `xi-api-key`, 15 minutes): https://elevenlabs.io/docs/eleven-agents/customization/authentication
