# SomkobDrive — Paper & Ink

Native macOS adaptation of the user-supplied Paper & Play design reference at `/Users/Macbook/Documents/ANT/pheetlobster/DESIGN.md`.

- Continuous warm paper `#F1F0EB`, sidebar canvas `#EAE9E2`, ink `#1B1C1A`, muted text `#62645D`, hairlines `#CFD0C6`, olive accent `#343C30`.
- Light appearance for the app window and opaque floating status. Keep menus and system permission dialogs native.
- Open settings rows with thin rules, small uppercase section labels, generous spacing, monochrome symbols and restrained corners. Red/orange/green communicate actual recording, warnings and readiness.
- Bundle Uncut Sans regular/medium/semibold/bold with a Noto Sans Thai fallback. Fonts register for this process only; they are not installed into macOS. Licensing is included under `Support/Fonts` and copied into the app bundle. WOFF2 files from the reference were losslessly decompressed into desktop TTF resources.
- Desktop scale: 36 pt page headings, 14 pt row titles, 12.5 pt supporting copy with relaxed Thai line spacing. Actual key suffixes and code/data may use monospace.
- App icon: the owner's green plush frog with a black bow tie on a softly frosted Liquid Glass rounded-square tile. Artwork generated with the built-in imagegen tool from the owner-provided reference; transparent margins are preserved. `Support/build-icon` packages the approved `Support/SomkobDrive-icon.png` into all ICNS resolutions. The bundle loads `SomkobDriveIcon.icns` directly for its Dock tile. Functional microphone/status glyphs remain simple template symbols.
- Preserve SomkobDrive branding, navigation, voice controls, saved credentials, AI provider choices and confirmation behavior. Saved keys display only their final four characters.

Shared primitives live in `Sources/SomkobDrive/UI/Style.swift`; layout in `HomeWindow.swift`; floating status in `Overlay.swift`. `Support/build-app` bundles fonts. The existing `--render-ui` command produces offline visual previews without starting AI or recording audio.

## Project identity and compatibility

The Swift package and executable are `SomkobDrive`, the shared module is `SomkobDriveCore`, and tests are `SomkobDriveCoreTests`. Source folders match these names. The macOS bundle identifier `local.skydive-lab.dive`, legacy Keychain service, saved settings and speech model folders remain stable so existing credentials and permissions survive. The inherited experimental Windows implementation keeps its original project/asset names; this fork's custom branding and Thai speech implementation target macOS.
