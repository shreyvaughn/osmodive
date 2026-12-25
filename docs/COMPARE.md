# OsmoDive compared
Other tools checked 2026-12-16. OsmoDive updated 2026-12-17. Page for recording: `docs/compare.html`. "Not found" means a search of that project's code and guide showed nothing. "Not stated" means OpenAI's two pages do not say.

|  | OsmoDive | OpenAI Skydive | Freefall | Opensky | TipTour | OpenSkydive (Nafis) | OpenSkydive (Nexting) |
|---|---|---|---|---|---|---|---|
| Price | Free + your model | ChatGPT Pro or Business Premium | Free + your model | Free + your model | Free + your model | Free + your model | Free + your agent plan |
| Runs on your Claude login | Yes | No | API key only | Not listed | Not listed | API key only | Yes, Claude Code |
| Runs on a ChatGPT plan | Yes, through Codex (tested) | Yes | Yes, through Codex | Yes, through Codex | Yes, through Codex | API key only | Yes, through Codex |
| Local model option | Yes (not tested) | No | Yes | Yes | Speech only | Yes | Your own endpoint |
| How it reads the screen | Control names and text; one picture only when needed, if you allow it | Sees the screen (method not stated) | Screen stream | Screenshots or live screen | Detected labels; screenshots optional | Local OCR; screenshots if you allow | Screen images and control names |
| Screen pictures leave the Mac | Only if you allow it, one at a time | Yes, OpenAI says not kept | Yes, unless model is local | Yes, unless model is local | Only if you allow it | Only if you allow it | Yes, when shared with the agent |
| Speech to text | On the Mac | Not stated | Depends on the model | Cloud or local Whisper | Cloud or local | On the Mac | On the Mac by default |
| Talk without holding a key | Yes | Yes | Preview (Live mode) | Yes | Yes, conversations | Yes | Yes |
| Starts before you finish talking | Yes, opens apps | Yes | Yes | Listens ahead, acts after | Scans only | Prepares, if turned on | Not found |
| Steps allowed per request | 60 rounds or 20 min | Until usage runs out | 6 rounds by default | 20 rounds | 1 action per turn | 12 by default, 24 max | Set by the agent |
| Requests at the same time | Up to 3, taking turns with the mouse and keyboard | You can redirect it; more than one not stated | One, a second is refused | One, a new one replaces it | One, a new one replaces it | One, a new one replaces it | One, a new one replaces or steers it |
| Remembers for follow-ups | Last 8, until you quit, and it can go back to them | Yes, limit not stated | Yes, notes and recent requests | Depends on the model path | During a live conversation | Yes, last 12 entries | Yes, kept by your agent |
| Simple commands with no AI | Yes | Not stated | Yes | Yes | Not found | Yes | Yes, a few |
| Slow reading scroll, speed by voice | Yes | Not stated | Not found | Not found | Not found | Not found | Not found |
| Opens Notification Center | Yes | Not stated | Not found | Not found | Not found | Not found | Not found |
| Moves to a stronger model when stuck | Yes, on a Claude plan | Not stated | Not found | Not found | Not found | Not found | Not found |
| Stops when you click or type | Yes | Can pause | Yes, except in background mode | Yes | Escape or stop only | Yes | Yes |
| Eye tracking | Yes, rough; learns from your clicks (accuracy not measured) | Not stated | Allows a separate eye tracker | Not found | Not found | Not found | Not found |
| Gives the mic to Superwhisper | Yes, by itself | Not stated | Not found | Not found | Not found | Not found | Not found |
| Asks before send, delete, pay | Yes, can be turned off | Told to watch it | Yes, by default | Left to the model | Not found | Yes, every input by default | Depends on the access you give |
| Understands pictures and video | Pictures, if you allow it; video as single pictures | Yes | Yes | Yes | Optional | Optional | Yes |
| Works on | Mac (Apple silicon) | Mac (macOS 26+) | Mac | Mac, Windows, Linux | Mac | Mac | Mac |
| Install | Build on this Mac | Inside ChatGPT | Build it yourself | Ready download | Ready download | Build it yourself | Build it yourself |
| Public code | Yes, MIT | No | Yes, MIT | Yes, MIT | Yes, MIT | Yes, MIT | Yes, MIT |
| GitHub stars, 16 Dec 2026 | Not published | Closed | 16,418 | 2,170 | 770 | 70 | 22 |

## Every OsmoDive feature
**Speed**
- Simple commands run with no AI call (12 ms median to the first step)
- Opens an app while you are still talking
- Plans early, before your last word
- Up to 3 requests at once: they think at the same time and take turns with the mouse and keyboard
- A request for an app that is busy waits its turn

**Voice**
- Hold right Option or your own shortcut, or double tap for hands-free
- Speech becomes text on your Mac (Parakeet)
- Gives the microphone to Superwhisper and other recorders by itself
- Can listen only after its name, "OsmoDive"
- Hands-free ends on lock, sleep or 30 quiet minutes

**Understanding**
- Wishes work: "Where are my AirPods?" opens Find My
- Interrupt it: it holds still while you talk, then changes the running request
- Follow-ups work: "no, the other one"
- Goes back to any of your last 8 requests: "check the status of that"
- "This" and "here" use your pointer or your eyes
- Eye tracking with the normal webcam, which learns from your clicks
- Finds windows by place: "close the app above Claude", with no picture
- Sees images, charts and unnamed buttons with "Look at pictures" on

**Longer work**
- Up to 60 rounds or 20 minutes per request, with notes between apps
- Reads long pages and scrolls by itself
- Slow reading scroll: faster, slower, stop
- Opens and reads Notification Center
- Tries another way when a step fails, then a stronger Claude model

**Control and privacy**
- Two modes: ask before risky steps, or never ask
- Password fields and dangerous shell text are refused in both modes
- A click, a key or "stop" ends everything
- Reads control names and text first. Takes a screen picture only when a request needs one, and only if you switch that on
- Audio and camera pictures stay on the Mac
- Private logs without your words, with no account, server or tracking

**Your choice of AI**
- Claude plan (tested)
- ChatGPT plan, local model, or API key (built, not tested with real accounts)

## Speed (different tests, not a ranking)
| App | Test | Result | Source |
|---|---|---|---|
| OsmoDive | First step with no AI | 12 ms | Median of 71 logged requests, after speech is recognised |
| OsmoDive | First step when Claude plans | 1.9 s | Median of 99 logged requests, tests included |
| OpenAI Skydive | One click on a moving target | 276 ms, 178 ms at Fastest | OpenAI video, as quoted by Nexting |
| Opensky | Spoken "scroll down" | 266 ms | Own test, end of speech to screen change |
| OpenSkydive (Nafis) | "Click Star" typed | 88 ms | Own test, text to change |
| OpenSkydive (Nexting) | Spoken local command | about 620 ms | Own test, end of speech to hit |

## Reading the screen: names or pictures
OsmoDive asks macOS for the names of buttons, fields and rows ("button Settings", "field Search"). It works like a screen reader. Other tools send a picture of the screen and the AI finds the button in it.

| | Names and text (OsmoDive default) | Pictures (OsmoDive only when needed) |
|---|---|---|
| Click position | Exact, from macOS | Judged by the AI from the picture |
| Private data | Only names and text leave the Mac | Everything visible leaves the Mac, unless the model is local |
| Photos, video, games, drawings | Cannot see them | Works |
| Apps with badly named buttons | Often fails | Works |
| Size of one look | About 1,200 tokens for 120 controls | About 1,560 tokens for a 1456 x 816 picture |

OsmoDive uses names first. With "Look at pictures" on, the AI can ask for one picture when names, text and the window list cannot answer. It shows the app in use, inside the area of its window, or the whole screen. The AI chooses which. The picture stays in the conversation with the AI until that request ends, where it costs little because it is cached. A request can take at most 8, and simple commands never take one. Other tools that stream the screen send a picture for each plan, also when names would do.

In a test with Claude Sonnet 5.5 and a made-up drawing, a 1280 x 800 picture added about 1,350 tokens, and Claude gave the exact middle of a box in 0.8 s. Taking a picture inside the app has not been tested live yet.

## Cost
| | What you pay |
|---|---|
| OsmoDive, simple commands | Nothing, no AI call |
| OsmoDive, Claude or ChatGPT plan | Counts toward the plan you have |
| OsmoDive, one picture at API prices | About $0.0035, only when a request needs one |
| OsmoDive, local model | Nothing per request (not tested) |
| OsmoDive, API prices | About $0.006 per round with Claude Sonnet 5.5 |
| OpenAI Skydive | Needs ChatGPT Pro (from $100 a month) or Business Premium in most countries |
| The other open tools | Free, plus the model you connect. Free with a local model where supported |

The API figure is an estimate: one round with 120 controls measured 2,550 cached and 2,008 new input tokens. Prices per million tokens: $0.10 cached, $2.50 new (cache write), $10 output. It was measured before the picture rules were added, which add a little cached text. Up to three early plans per request can add to it, and a long job has many rounds.

## Sources
- [OpenAI help: Using Skydive on your Mac](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac)
- [OpenAI announcement](https://community.openai.com/t/meet-skydive-use-your-computer-at-the-speed-of-thought/1431315)
- [Freefall](https://github.com/walidboulanouar/freefall)
- [Opensky](https://github.com/saadkamal/opensky)
- [TipTour](https://github.com/milind-soni/tiptour-macos)
- [OpenSkydive (Nafis)](https://github.com/nafisfaysal/OpenSkydive)
- [OpenSkydive (Nexting)](https://github.com/Nexting-ai/open-skydive)
