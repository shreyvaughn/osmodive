# Thai + English speech through ElevenLabs Scribe

Primary fork: `https://github.com/Pheethy/SomkobDrive`, branch `feat/elevenlabs-scribe-thai`.

Source checkout: `/Users/Macbook/Documents/ANT/osmodive-mod`.

Listening > Speech to Text > paste the ElevenLabs key into the secure field and Save Key, then enable ElevenLabs Scribe. The key needs Speech to Text permission. It is stored with the existing Keychain store for api.elevenlabs.io. It is never stored in source or defaults.

Hold right Option, speak Thai with English app names, and release. This sends at most 45 seconds of 16 kHz mono PCM to the ElevenLabs transcription endpoint using scribe_v3, Thai primary and English secondary. No Agent ID or ElevenLabs conversational agent is used. The resulting text follows the existing AI planner and safety checks. ChatGPT remains the AI provider.

Audio stays in memory until release, is not saved locally, and is uploaded to ElevenLabs. ElevenLabs charges usage and applies its account retention settings; this integration does not promise zero server retention. No automatic retry or fallback to English is performed on failure. Cancellation invalidates pending results. Empty audio without detected voice is not uploaded. Commands wait for the complete transcript, without live partial words. Hands-free uses the existing echo-cancelled microphone and local voice activity detection. One second of silence submits a complete phrase; brief pauses remain in one request. Silence and very short clicks are discarded locally. The uploader processes one request at a time with at most two queued requests. Overload or API errors stop hands-free rather than retrying or silently dropping a command. Stop, lock, sleep and microphone interruptions invalidate pending transcripts. Background voices can be uploaded too; the optional name filter runs after transcription, so it does not prevent that upload. Spoken “หยุดฟัง” or “stop listening” switches hands-free off once recognized; a click/keypress immediately stops pending work. Hands-free remains off at launch and stops after 30 quiet minutes. Disable Scribe to return to the local engine. Thai risky button labels are guarded conservatively, and confirmation requires clicking Yes or No.

The earlier ElevenLabs Agents draft in the dashboard is unused and need not be published.

Validation: offline tests cover request framing and Thai/English hints, transcript preservation and limits, redacted failures and Thai safety. A real microphone/API test is still needed after the owner enters their key.
