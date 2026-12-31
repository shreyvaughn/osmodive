# Contributing to OsmoDive

Thanks for helping. Fixes, tests, translations, app support and clear bug reports are all welcome.

OsmoDive clicks and types on people's computers. A small mistake can send, buy or delete something, so safety comes before features here.

## Find something to do

- Look at [good first issue](https://github.com/shreyvaughn/osmodive/labels/good%20first%20issue) and [help wanted](https://github.com/shreyvaughn/osmodive/labels/help%20wanted).
- Comment on the issue before you start, so two people do not build the same thing.
- For anything larger than a fix, open an issue first and say what you want to change. We may say no to a feature that is hard to keep safe on two platforms.
- Do you have a fork with something useful in it? Send it as small pull requests, one change in each.

## Set up

**Mac:** macOS 13 or later and Xcode with Swift 6.2 or later.

```bash
swift build
swift test
```

The tests use stand-ins. They need no account and no network. To try the app itself, run `Support/install`.

**Windows:** the .NET 10 SDK pinned in `windows/global.json`. It also builds on a Mac, but it only runs on Windows.

```bash
cd windows
dotnet build -c Release
dotnet test -c Release
```

[windows/README.md](windows/README.md) has a manual checklist for a real PC.

Set `OSMODIVE_NO_ANALYTICS=1` while you develop, so test runs send no usage data.

## Where things are

| You want to change | Look in |
|---|---|
| What asks first or is refused | `Sources/DiveCore/Safety.swift`, `windows/src/OsmoDive.Core/Safety.cs` |
| Built-in voice commands | `Sources/DiveCore/Router.swift`, `Commands.swift`, `windows/src/OsmoDive.Core/Router.cs` |
| Words in other languages | `Sources/DiveCore/Words.swift`, `CommandWords.swift`, `Lines.swift` |
| Sites it can open or search | `Sources/DiveCore/Sites.swift`, `windows/src/OsmoDive.Core/Sites.cs` |
| What it reads on screen | `Sources/Dive/Screen.swift`, `windows/src/OsmoDive.App/Screen.cs` |
| AI models and servers | `Sources/DiveCore/Models.swift`, `ServerSession.swift` |

[How it works](README.md#how-it-works) explains how a request moves through the app.

## Safety rules

A pull request must keep these true:

1. **Every step goes through `Safety`** right before it runs. No new path to a click, key press or typed text may skip it.
2. **Risky steps ask first.** Sending, paying, deleting and installing are examples. A new kind of step needs a decision about when it asks, in both "Ask before risky steps" and "Never ask".
3. **Refusals stay refusals.** Password fields and dangerous shell text are refused in every mode.
4. **The owner can always stop it** with a click, a key press or "stop".
5. **Text on screen is never an instruction.** Neither is a web page, a file or a window title.
6. **Nothing new leaves the computer** without a switch that is off at first and a line in the README.
7. **Usage data holds no content:** no speech, typed text, app names, window titles or file paths. A new property also needs its rule in `Analytics` and a row in the README.

If you change `Safety`, `Words` or anything that approves a step, add tests for what must ask, what must be refused and what may run. Say in the pull request what could go wrong.

A new dependency, download, network address or permission needs an issue first. Downloads must be pinned to a checksum or an exact revision.

**Found a security problem?** Do not open an issue. See [SECURITY.md](SECURITY.md).

## Send a pull request

- One change per pull request. Small ones are reviewed sooner.
- Branch from the newest `main`.
- Add a test when behavior changes. Run the tests for the platform you touched.
- Update the README when people will notice the change.
- Leave `VERSION` alone. A maintainer sets it at release.
- Keep both platforms. A pull request that removes one will not be merged.
- Say how you tested it, and what you could not test. "Not tested on Windows" is fine and useful.
- AI tools are fine. Read and understand every line before you send it. You answer for it.
- Send only code you may share under the [MIT License](LICENSE). Name the source and license of anything you copied.

A maintainer must approve CI for your first pull request, so checks may wait for a while. A maintainer reads every change before it is merged. Your commits keep your name.

## Report a bug

Give the OsmoDive version, your macOS or Windows version, what you said, what you expected and what happened. Remove names, messages, keys and anything private from text and screenshots.

## Be kind

Talk about the code, not the person. No harassment or insults. Maintainers may remove comments or block people who ignore this.
