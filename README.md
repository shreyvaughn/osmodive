# OsmoDive: a free, open source alternative to OpenAI Skydive for Mac

**Talk to your Mac and AI clicks, types and scrolls for you.** OsmoDive is a voice-controlled computer-use agent for macOS. It runs on the Claude plan you already have, or on a ChatGPT plan, a local model (Ollama, LM Studio) or an API key.

[![CI](https://github.com/shreyvaughn/osmodive/actions/workflows/ci.yml/badge.svg)](https://github.com/shreyvaughn/osmodive/actions/workflows/ci.yml) [![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE) ![macOS 13 or later](https://img.shields.io/badge/macOS-13%2B-black?logo=apple) ![Swift 6.2](https://img.shields.io/badge/Swift-6.2-orange?logo=swift)

[Website](https://dive.osmosync.com) · [Watch the demo](https://youtu.be/fehJJVGhUUU) · [Install](#install) · [OsmoDive vs Skydive](#osmodive-vs-openai-skydive) · [Privacy](#privacy-and-analytics) · [FAQ](#faq)

[![Skydive, but free: OsmoDive demo video. Open source, runs on Claude.](docs/images/osmodive-video.jpg)](https://youtu.be/fehJJVGhUUU)

Control your Mac by talking. Hold **right Option** (or a shortcut you choose), say what you want, let go. Or switch on hands-free and just talk.

"Open Notes and write a shopping list." "Where are my AirPods?" "Keep scrolling." "I don't like this one, show me something else."

- **Fast:** simple commands run with no AI call at all.
- **Names first, pictures only when needed:** it reads the names of buttons, fields and rows through macOS Accessibility. If you switch it on, the AI can ask for one picture when names are not enough.
- **Your choice of AI:** a Claude plan, a ChatGPT plan, a local model, or an API key.
- **Speech stays on your Mac.**

> **Early version.** It clicks and types for you, and it can make mistakes. Text on a web page could also try to mislead the AI. Keep "Ask before risky steps" on until you trust it, and do not leave it alone with anything important.

## What you need
- macOS 13 or later (Intel or Apple silicon). "Look at pictures" needs macOS 14 or later.
- Xcode with Swift 6.2 or later
- One AI from the table below
- For hands-free and the best speech recognition (NVIDIA Parakeet, recommended): Apple silicon and about 2.5 GB of disk space. Intel Macs use Apple's speech recognition.

## Install
> **Cloned before v0.6.0?** Run `git pull && Support/install` once in your clone. From then on OsmoDive checks for updates by itself.

Run this inside this folder.

```bash
Support/install
```

On Apple silicon, OsmoDive then offers Parakeet speech (recommended, about 2.5 GB) on the Home page of its window. Click "Set Up" and keep the app open. It installs on its own, with no Homebrew needed, and starts Parakeet when it finishes. Until then holding right Option uses Apple's speech recognition. You can also run `Support/setup-speech` in this folder.

Then allow three things when macOS asks: **Accessibility** (to read controls and click), **Microphone** and **Speech Recognition**. Eye tracking also asks for the camera, and "Look at pictures" for **Screen & System Audio Recording**. Both only if you turn them on. macOS wants OsmoDive reopened after you allow pictures, and may ask you again from time to time. Without an Apple Development certificate (free with an Apple ID in Xcode), `Support/install` signs the app ad hoc, so macOS asks again after each new build.

## Updating
OsmoDive asks GitHub for the newest release when it starts and once a day. Only that request is made, with no sign-in and nothing about you. When a newer version is out, the OsmoDive window and the menu bar icon show "Update available" with an Update button.

- **Update** opens Terminal and runs `git pull --ff-only` and `Support/install` in the clone you installed from, then OsmoDive opens again.
- **If the clone has your own changes,** is on another branch or has moved, Update opens the [releases page](https://github.com/shreyvaughn/osmodive/releases) instead. Update it by hand with `git pull && Support/install`.
- **To switch it off,** turn off "Check for updates" in the OsmoDive window.

Each release comes from the `VERSION` file. When a change to it reaches `main`, CI tags it and publishes a GitHub Release with the Windows zips.

## Choose your AI
Pick it in the OsmoDive window under "AI Model". On first start OsmoDive checks what is already set up on this Mac and uses it, Claude first, then ChatGPT. A running Ollama or LM Studio is filled in when you pick "Local model". Each choice shows "Ready", "Not signed in" or "Not set up". "Set Up" opens Terminal to install the tool and sign you in, and OsmoDive switches over once you are signed in.

| Choice | What you need | Cost | State |
|---|---|---|---|
| Claude plan | [Claude Code](https://code.claude.com), signed in | Counts toward your plan | Tested |
| ChatGPT plan | [Codex CLI](https://github.com/openai/codex), signed in with ChatGPT (`codex login`) | Counts toward your plan | Beta. Pick a recommended model, or one under "Other models" (they work but may be slower). Tested on a ChatGPT Go plan with Codex 0.179 |
| Local model | [Ollama](https://ollama.com) or LM Studio, running on this Mac | Free | Beta, not tested with a real model |
| API key | Any server with the OpenAI chat format: OpenAI, OpenRouter, Gemini and others | You pay per request | Beta, not tested with a real account |

- OsmoDive never reads your Claude or ChatGPT sign-in. It starts the official command line program, which handles that itself. To see if you are signed in it runs `claude auth status` and `codex login status`.
- Codex runs with its shell, apps, web search, MCP servers and every other optional feature switched off. If the shell or another known tool stays on, OsmoDive does not start it.
- API keys are saved in your macOS keychain, one per server. "Get a Key" opens the key page for OpenAI, OpenRouter or Gemini. "Paste" fills the key from your clipboard if it looks like one. "Test" checks it with free calls, such as the model list, never a paid request.
- Want another model? "Copy Setup Prompt" copies a prompt for Claude Code, Codex or any AI. Paste it there and it walks you through the setup. It tells your AI never to ask for your key: you paste the key into OsmoDive only.
- Your AI provider's terms apply. Check that yours allows this use of your plan.
- A small local model will follow the steps less well than a large one.

## Use it
- **Talk:** hold right Option, or tap it twice for hands-free. Letting go ends a request. In hands-free, a short pause ends it.
- **Several at once:** start a second or third request while the first one runs. They think at the same time and take turns with the mouse and keyboard. A request for an app that is busy waits.
- **Stop:** say "stop", or click or press any key. That ends every running request. "Stop listening" ends hands-free.
- **Your own shortcut:** in the OsmoDive window, open "Listening" and press "Record", then the keys you want. It can be right Option, right Command, right Control, the Globe key, an F-key, or a key with modifiers such as Control+Option+Space. Holding and tapping twice work the same with each. "Reset" brings back right Option. OsmoDive refuses keys you type with and common shortcuts such as Command+C, and says why. It cannot always tell that another app uses the same keys. If both react, pick another one.
- **Point:** say "this" or "here" with the pointer on something, or look at it with eye tracking on.
- **Eye tracking (experimental):** rough, an area of the screen rather than a point. Press "Set up again" and follow the dots for about 40 seconds. It then learns from where you click. "Show a ring where I look" shows its guess.
- **Windows by place:** "close the app above Claude", "go to the window on the left". It works from the places of your open windows and needs no picture.
- **Look at pictures:** off at first. Needs macOS 14 or later. Switch it on for images, charts, drawings and buttons without a name. The AI gets one picture of the app in use, inside the area of its window, or of the whole screen. The AI chooses which, and is told to ask only when a request needs it. A request can use up to eight. Names stay the default, because they are faster and more exact.
- **Long jobs:** one request can take up to 60 rounds or 20 minutes. It looks at the screen after each round and keeps notes between apps.
- **Follow-ups:** "no, the other one" works. It remembers the last eight things you asked, what came of them and where, until you quit the app. This stays in memory and is never written to disk.
- **Interrupt it:** speak while it works and it stops clicking and typing until it knows what you mean. "No, the other one" or "make it blue" changes the running request, and it keeps the steps that were right. A separate wish runs next to it. "Stop" ends everything, and what you say next can correct the stopped request. In hands-free, other voices in the room can hold it still for up to about 10 seconds.
- **Only after its name:** in hands-free, switch on "Only listen after OsmoDive". Then it ignores all talk that does not start with "OsmoDive". You can also say the name, wait, and then say what you want. "Stop" works without the name. Holding the talk shortcut never needs the name.
- **Go back:** "go back to that", "is the download finished?". It returns to the app and window of that request and reads how it stands now. On a website it returns to the window, which may show another page by then.
- **If it ignores you:** start with "OsmoDive" or "Dive".

It starts before you finish the sentence: "Open Spotify and..." opens Spotify while you say the rest. Everything else waits for your last word. While you talk the AI may already plan. With a plan or an API key, those early plans count as usage (up to three per request with Claude or ChatGPT, one with an API key, none with a local model).

Hands-free is off at launch. It switches off when the screen locks or sleeps, and after 30 quiet minutes. It lets go of the microphone while another app records. To use it in a call, switch on "Keep listening during calls" under "Listening": it then acts only on requests that start with "OsmoDive", and on "stop". To talk without the name there, switch off "Say OsmoDive first in calls": the words it hears in the call then go to your AI model as text, which picks out the commands, and that counts toward your plan. The people in the call still hear you, unless you mute yourself there.

## Two modes
- **Ask before risky steps** (default): sending, deleting and paying wait for your Yes. In hands-free, Yes needs a click, because the microphone hears other people too.
- **Never ask:** every step runs, including sending, deleting and paying.

Password fields and dangerous shell text are refused in both. So are web addresses you did not say: it searches for them instead. With "Never ask" it types in a terminal, code editor or AI app only when you name that app or it was in front when you spoke. These checks are rules written in code. They lower the risk, and they cannot catch everything.

## What leaves your Mac
Simple commands send nothing. For everything else, your chosen AI gets:
- your request, and up to eight earlier ones with their app, window title and result
- the name of the app in front, the names of your installed apps, and the names of visible controls (a list row can contain an email subject, for example)
- the visible text of a window, when the request needs reading
- the names and places of your open windows, when you talk about where something is
- a picture of one window or the whole screen, only with "Look at pictures" on and only when a request needs to see. It can hold anything visible there, such as messages. OsmoDive leaves its own window and known password apps out, and never saves a picture to disk

In hands-free, talk that is not a command also goes to the AI, which is told to ignore it. With "Only listen after OsmoDive" on, talk without the name stays on your Mac. Anything said near the microphone could also lead to a picture while "Look at pictures" is on. Audio and camera pictures never leave the Mac. With a local model, nothing in this list leaves the Mac either. Websites and searches you ask for open in your browser as usual.

OsmoDive has no account and no server of its own. Timings are written to `~/Library/Logs/Dive/timings.jsonl` on your Mac, without your words. Anonymous usage data, with nothing from the list above, is described in [Privacy and analytics](#privacy-and-analytics).

## Privacy and analytics
OsmoDive sends anonymous usage data so we can see what breaks, what is slow and which features people use. It is on by default, and one switch turns it off. It never sends what you said or typed, your speech, your screen or what is on it, the names of apps you open, window titles or file paths.

**How to turn it off:**
- Mac: in the OsmoDive window, switch off "Share anonymous usage data".
- Windows: in settings, set "Share anonymous usage data" to Off.
- Anywhere: set the environment variable `OSMODIVE_NO_ANALYTICS=1` or `DO_NOT_TRACK=1`. Either one overrides the switch.

When it is off, the events still waiting are deleted and nothing more is sent.

**Where it goes:** [PostHog](https://posthog.com) Cloud US (`us.i.posthog.com`). Every event says not to store your IP address (`$ip` is null), not to look up your location from it (`$geoip_disable`), and not to build a person profile (`$process_person_profile` is false). The project key in the code can only add events, never read them.

**Who you are to us:** a random ID made on first use and kept in a file on your computer. It has no link to your hardware, your name or your account. Delete the `analytics` folder below to get a new one.

**Every event and every property.** Each event also carries `app` (always `osmodive`), `platform` (`macos` or `windows`), `version` and the random ID. Code in `Sources/DiveCore/Analytics.swift` and `windows/src/OsmoDive.Core/Analytics.cs` drops any other key, and any value that does not fit its rule, before an event is queued. Tests check this.

| Event | Properties | When |
|---|---|---|
| `osmodive_app_started` | `os`, `os_version` (such as 15.2.0), `arch`, `engine` (parakeet, whisper or apple), `ai_provider` (claude, chatgpt, local or api), `language` (two letters, such as en) | Each start |
| `osmodive_daily_active` | none | At most once a day |
| `osmodive_setup_step` | `step` (claude_code, speech, mic or permissions), `status` (started, done or failed), `error_kind` (a short code such as signed_out or denied), `seconds` | A setup step starts, ends or fails |
| `osmodive_speech_engine` | `engine`, `install_seconds`, `load_ms` | The speech model is installed or loaded |
| `osmodive_task` | `outcome` (finished, failed or cancelled), `steps` (how many actions), `total_ms`, `first_response_ms` (time to the first action), `error_kind` (the error's type name, such as Miss), `lane` (instant, live, plan or strong) | A request ends |
| `osmodive_error` | `error_type` (the exception's type name), `frames` (up to six function names from the top of the stack, with no file paths), `source` (crash, ui, task, exception or unclean_exit), `fatal` | Something fails that should not |
| `osmodive_settings_changed` | `setting` (its name), `value` (only for a switch or a choice, such as on, off, never or rightctrl; for a shortcut you record only its kind, such as combination, never the keys) | You change a setting |

Error messages are never sent, only type names, because a message can quote a window or a file.

**How it is sent:** events wait in memory and in a small file, and go out in batches every 60 seconds and when you quit. A send that fails, or takes more than 5 seconds, is dropped quietly and tried again later. At most 500 events wait; older ones go first. Sending never holds up the talk key, the screen reading or the window.

**On your computer:** Mac `~/Library/Application Support/Dive/analytics/`, Windows `%LOCALAPPDATA%\OsmoDive\analytics\`. The folder holds `install-id`, `queue.jsonl` (events not sent yet), `last-active` (the day of the last daily event) and `running` (to notice a crash at the next start).

## What it cannot do
- Follow video or games live. It sees single pictures, and only with "Look at pictures" on.
- Work well in apps that name their buttons badly while "Look at pictures" is off.
- Track your eyes precisely. A webcam gives an area, not a point, and the accuracy has not been measured.

See [docs/COMPARE.md](docs/COMPARE.md) for how it differs from other tools.

## OsmoDive vs OpenAI Skydive
|  | OsmoDive | OpenAI Skydive |
|---|---|---|
| Price | Free and open source (MIT). Uses an AI plan you already have | Needs ChatGPT Pro, from $100 a month, on a personal account |
| AI | Claude plan, ChatGPT plan, local model or API key | ChatGPT |
| Works on | macOS 13 or later, plus an early Windows version | macOS 26 or later |
| Reads the screen | Control names first, one picture only when needed and if you allow it | Sees the screen |
| Source code | Public | Closed |

The full comparison with Freefall, Opensky, TipTour and other open source Skydive alternatives is in [docs/COMPARE.md](docs/COMPARE.md).

## How it works
1. Key down: the app scans the front window while you talk (`Screen.swift`).
2. Speech becomes text on the Mac (`Speech/`). Apple shows live words and NVIDIA Parakeet decides the final text.
3. `Router.swift` runs simple commands with no AI call.
4. Anything else goes to the AI as a numbered list of control names. It answers with one step per line, and each step runs as it arrives.
5. When names are not enough, the AI can ask for a picture (`Look.swift`), if you allow it.
6. `Safety.swift` checks every step.

To add another AI, write one type that follows `Brain` (`ClaudeSession.swift`) and add it to `Models.swift`.

Tests: `swift test`. They use stand-ins, so they need no account and no network. They use the Python 3 that comes with Xcode.

Code, log and settings names still say "Dive", the first name of this project.

## FAQ
**Is there a free alternative to OpenAI Skydive?** Yes. OsmoDive is free and open source under MIT. You talk, and it clicks, types and scrolls on your Mac with the AI plan you already have.

**Does it work with Claude?** Yes. It uses your Claude Code login, so requests count toward your Claude plan. No API key is needed.

**Does it work with ChatGPT or Codex?** Yes, through the Codex CLI signed in with ChatGPT. Pick any model your plan offers, including the ones under "Other models".

**Can it use a local model?** Yes, through Ollama or LM Studio. This path is built but not tested yet. Speech becomes text on your Mac. The names and text it reads still go to the AI you choose.

**Does it work on Windows?** An early Windows version is in [`windows/`](windows/). It has not been tested on a real Windows PC yet.

**Is it safe to let it click for me?** It is an early version and it makes mistakes. Keep "Ask before risky steps" on. Any click or key press by you stops it.

## Windows (early, experimental)
OsmoDive is a Mac app first. The Mac version is the one we tune and test. A Windows version is being built in [`windows/`](windows/) as an addition. It has not been tested on a real Windows PC yet.

- **What it has:** hold Right Ctrl to talk, or type a request. It reads control names through Windows UI Automation and clicks, types and scrolls for you with your Claude plan. Speech runs on your PC with a local Whisper model.
- **What it lacks for now:** hands-free, "Look at pictures", windows by place, eye tracking, a ChatGPT plan, local models and API keys.
- **What you need:** Windows 10 (2004) or later, or Windows 11, on x64 or ARM64. The .NET 10 Desktop Runtime. [Claude Code](https://code.claude.com) for Windows, signed in.
- **Updates:** download the zip for your PC from the [releases page](https://github.com/shreyvaughn/osmodive/releases). From then on, Update in the tray menu or settings installs each new version.
- **How to build and test:** see [windows/README.md](windows/README.md). The plan is in [docs/WINDOWS-PLAN.md](docs/WINDOWS-PLAN.md).

Windows cannot control apps that run as administrator, so OsmoDive tells you when it meets one.

## License
MIT. See [LICENSE](LICENSE) and [NOTICES.md](NOTICES.md) for the projects it builds on.
