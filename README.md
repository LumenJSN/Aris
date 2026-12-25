<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset=".github/logo-dark.svg" /><img alt="Aris" src=".github/logo-light.svg" width="320" /></picture>
</p>

<p align="center">
  <a href="https://github.com/LumenJSN/Aris/releases/latest"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/release-v1.3.4.svg?variant=default&amp;size=sm&amp;color=2f5bea&amp;logo=lu:Sparkle&amp;logoColor=ffffff&amp;mode=dark" /><img alt="latest release" src="https://shieldcn.dev/badge/release-v1.3.4.svg?variant=default&amp;size=sm&amp;color=2f5bea&amp;logo=lu:Sparkle&amp;logoColor=ffffff&amp;mode=light" /></picture></a>
  <a href="https://arismac.app"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/website-arismac.app.svg?logo=lu:Globe&amp;variant=secondary&amp;size=sm&amp;mode=dark" /><img alt="Website: arismac.app" src="https://shieldcn.dev/badge/website-arismac.app.svg?logo=lu:Globe&amp;variant=secondary&amp;size=sm&amp;mode=light" /></picture></a>
  <picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/macOS-14%2B_Apple_silicon_and_Intel.svg?logo=apple&amp;variant=secondary&amp;size=sm&amp;mode=dark" /><img alt="macOS 14+ on Apple silicon and Intel" src="https://shieldcn.dev/badge/macOS-14%2B_Apple_silicon_and_Intel.svg?logo=apple&amp;variant=secondary&amp;size=sm&amp;mode=light" /></picture>
  <picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/Swift-5.svg?logo=swift&amp;variant=secondary&amp;size=sm&amp;mode=dark" /><img alt="Swift" src="https://shieldcn.dev/badge/Swift-5.svg?logo=swift&amp;variant=secondary&amp;size=sm&amp;mode=light" /></picture>
  <a href="LICENSE"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/license-Apache--2.0.svg?logo=lu:Scale&amp;variant=secondary&amp;size=sm&amp;mode=dark" /><img alt="Apache-2.0 license" src="https://shieldcn.dev/badge/license-Apache--2.0.svg?logo=lu:Scale&amp;variant=secondary&amp;size=sm&amp;mode=light" /></picture></a>
  <picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/languages-Korean_%C2%B7_English.svg?logo=lu:Languages&amp;variant=secondary&amp;size=sm&amp;mode=dark" /><img alt="Korean and English" src="https://shieldcn.dev/badge/languages-Korean_%C2%B7_English.svg?logo=lu:Languages&amp;variant=secondary&amp;size=sm&amp;mode=light" /></picture>
</p>

<h1 align="center">The best open-source OpenAI Skydive alternative for Mac</h1>

<div align="center">

**Aris is a free AI desktop agent that lives in your MacBook's notch.** Hold a key and talk, or type, and it clicks,
types and works across your apps. Use the AI you already have: Claude, ChatGPT through Codex, Gemini, your own API key
or a local model. It asks before it sends, writes or deletes.

**[Download Aris](https://github.com/LumenJSN/Aris/releases/latest)** · [50-second film](https://github.com/LumenJSN/Aris/releases/download/v1.0.0/Aris-launch-film.mp4) · [Get started](#getting-started) · [Compare with Skydive](#aris-vs-openai-skydive) · [How it works](#how-it-works) · [Safety](#safety-model) · [arismac.app](https://arismac.app)

</div>

<p align="center">
  <a href="https://github.com/LumenJSN/Aris/releases/download/v1.0.0/Aris-launch-film.mp4"><img src=".github/launch-film.webp" width="720" alt="Asking the notch to plan a Kyoto trip and have Claude fix a flaky test: Aris searches flights and stays, reads up on Kyoto, fixes the test in a terminal, then sends the plan after asking first." /></a>
  <br />
  <sub><a href="https://github.com/LumenJSN/Aris/releases/download/v1.0.0/Aris-launch-film.mp4">Watch with sound (50 s)</a></sub>
</p>

> [!WARNING]
> **Use at your own risk.** Aris lets an AI read and act on your Mac: messages, mail, files, calendar and other apps'
> windows. It asks before anything that writes, sends or deletes, but it is a personal project with no warranty.
> Read the [safety model](#safety-model) and the licence's disclaimer ([LICENSE](LICENSE), sections 7 and 8) before
> you grant it permissions.

## How it works

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset=".github/how-it-works-dark.svg" /><img src=".github/how-it-works-light.svg" width="860" alt="You talk, type or circle something. Aris sends it to the AI you chose. Every step the AI wants to take goes through a safety check on your Mac: reading runs right away, and sending, writing or deleting asks you first. The result goes back to the AI." /></picture>
</p>

The AI never touches your Mac directly. [Safety model](#safety-model) has the details.

## Aris vs. OpenAI Skydive

|  | Aris | OpenAI Skydive |
| --- | --- | --- |
| Price | Free and open source ([Apache 2.0](LICENSE)). You pay only for the AI you connect, or nothing with a local model | ChatGPT Pro or a Business Premium seat (Plus and Standard have a trial until January 2, 2027) |
| Runs on | macOS 14 or later, Apple silicon and Intel | macOS 26 or later, and Windows 10 or later |
| AI | Claude Code, Codex, Antigravity, API keys, Ollama, LM Studio | OpenAI's models |
| Sees the screen | When you ask, point at something or circle it | Live video of the screen in voice mode |
| Speed | One look and one step at a time, so slower | Built for real-time control |
| Also does | Messages, Mail, Calendar, files, dictation, background workers, skills, memory | Shows text and drawings on the screen |

Skydive details are from [OpenAI's documentation](https://learn.chatgpt.com/docs/features/skydive), checked on December 24, 2026.
Aris is an independent project, not affiliated with OpenAI.

## Getting started

1. Install Aris (see [Install](#install)) and open it. It sets up its background helper by itself and walks you
   through the permissions.
2. Give it a brain: log in to Claude Code, Codex or Antigravity, or add an API key or a local model in
   Settings › AI services (see [Brains](#brains)).
3. Hold <kbd>⌥ Space</kbd> and speak, or click the notch and type. If you use the ChatGPT app, its Chat Bar uses
   <kbd>⌥ Space</kbd> too: change one of the two shortcuts (Aris: Settings › Shortcuts).
4. When Aris wants to send, write or delete something, a **confirm card** shows exactly what will happen. Edit it,
   say yes, or cancel.
5. Hold the right <kbd>⌥</kbd> to dictate into any app. History, usage, to-dos and the calendar live in the side
   notches.

## Install

Requires a Mac with **Apple silicon** or an **Intel** processor (one universal app) and **macOS 14 Sonoma or later**.
The notch's glass look needs macOS 26; older systems get a plain dark notch. Macs without a notch work too.

Talking and dictation work on macOS 14 and later. On macOS 14 and 15 Aris listens with Apple's older speech engine,
which needs **macOS Dictation turned on** (System Settings › Keyboard › Dictation); it hears on the Mac when your
language has an on-device model, otherwise through Apple's servers. Polishing dictation in your own writing style
needs macOS 26.

1. [Download Aris](https://arismac.app/download?ref=github) (the latest `Aris-<version>.dmg`, also on
   [Releases](https://github.com/LumenJSN/Aris/releases/latest)) and open it.
2. Drag **Aris** onto **Applications**, then open it from there.

Or with [Homebrew](https://brew.sh), which also clears the download quarantine flag for you:

```sh
brew tap lumenjsn/tap
brew trust lumenjsn/tap     # Homebrew asks you to trust a third-party tap once
brew install --cask aris
```

Aris is signed with the project's own certificate ("Aris Release (Lumen JS)", self-signed, no Team ID) and is
**not notarized** (the project has no Developer ID), so the first launch is refused ("Apple could not verify Aris").
Allow it once, in one of these ways:

- **System Settings**: click Done, go to Privacy & Security, scroll down and click **Open Anyway** next to the Aris
  message, then confirm.
- **Terminal**: clear the download quarantine flag.

  ```sh
  xattr -dr com.apple.quarantine /Applications/Aris.app
  ```

Only do this for a copy you downloaded from this repository's Releases page. The release also has a `.zip` of the
same app and a `SHA256SUMS` file; compare with `shasum -a 256 Aris-<version>.dmg`. The official build includes the
onboarding's sounds and its recorded greeting.

**Updates** arrive by themselves from 1.3 on: Aris checks this repository's latest release at launch and once a
day, and a new version shows in the notice pill under the notch. With Settings › App › Updates › Update
automatically on (the default) it is downloaded in the background and installed when Aris is idle (the notch and
Settings closed, nothing running for 30 seconds), then Aris opens again; off, the
pill offers **Update now** / **Later**. Every release is signed with the same certificate and the update itself
with the project's update key ([Sparkle](https://sparkle-project.org)), so macOS keeps the permissions you gave and
no "Open Anyway" is needed again.

**Coming from 1.2.x** (which has no updater and was ad-hoc signed): install 1.3 by hand once, as above, and grant
the permissions once more. If a switch in System Settings already shows on, turn it off and on, or remove the row
with − and add Aris again. Your settings, memories and saved steps are kept.

### Build from source

Needs **Xcode 26 or later** (the full app, not only the command-line tools); no paid developer account.

```sh
git clone https://github.com/LumenJSN/Aris.git
cd Aris
./Scripts/build.sh    # the app, aris-agent and aris-tools, signed ad-hoc into build/Aris.app
```

Move `build/Aris.app` to `/Applications` and open it. `Scripts/deploy.sh` builds, checks, signs, swaps the installed
copy and restarts the helper in one step (`--rollback` puts the previous build back); [docs/BUILD.md](docs/BUILD.md)
explains every part and script.

With ad-hoc signing every rebuild is a new program to macOS, so permissions must be granted again. To keep them, sign
with a free "Apple Development" certificate from Xcode › Settings › Accounts:
`SIGN_ID="Apple Development" ./Scripts/build.sh`. The project contains no team id.

A build from source does not update itself: only copies signed with the release certificate do, so an official
release never replaces your own build. To get updates, install the release instead.

A build from source has no onboarding sounds (they are not in the repository, see
[OnboardingAudio](Aris/private/Aris/Onboarding/OnboardingAudio/README.md)); the Mac's own voice speaks the greeting.

## Features

- **Talk or type in the notch.** Answers, confirm cards and running work show in the notch; history, usage, to-dos
  and the calendar in the side notches.
- **Your choice of brain**: Claude Code (recommended), Codex, Antigravity, an API key or a local model. Every feature
  works on every brain.
- **Works on your Mac**: Messages, Mail, Notes, Calendar, Reminders, Contacts, Finder and files (convert, merge,
  shrink, move, undo), music, timers, weather, stocks, maps and currency. Any other app can be read and operated
  by Aris's own computer-use engine, in the background where the app allows it (an app that needs the front gets a
  brief turn there, then your front app comes back); [Peekaboo](https://github.com/openclaw/Peekaboo), downloaded on
  first use, is an option.
- **Sees what you point at**: ask about the screen, circle something with the gesture, or pick windows to ask about.
- **Dictation** into any app, with a learned dictionary and your own writing style, shown in a small pill at the
  bottom of the screen while the notch stays quiet. Talking and dictation work on macOS 14 and later (on 14 and 15
  with Apple's older speech engine; see [Install](#install)).
- **Hands-free conversation**, with on-device end-of-turn detection and barge-in with headphones (over the
  speakers, say its name or press the shortcut to stop it).
- **Teammates**: background workers (a clone of Aris, Claude Code in a terminal) that take a job and report back.
  Aris can also send a prompt into one of your running Claude Code sessions, after a confirm card.
- **Skills** in the open Agent Skills format (`SKILL.md` plus optional `scripts/`, `references/`, `assets/`), so
  skills made for Claude Code or Codex work unchanged on every brain. They are off until you turn them on, each is
  checked by a static scan ([SkillSpector](https://github.com/NVIDIA/skillspector)) and a review by your AI first, and
  a skill's scripts run only after you say yes.
- **Memory** of you and of how tasks went, kept on your Mac: see, confirm or delete each memory in Settings › Memory.
- **Korean and English** in the UI, the voice and the answers.

## Permissions

Aris asks for each one when a feature first needs it. Each is a single "Aris" row in System Settings › Privacy &
Security (the helper and tools inside the app count as the app).

| Permission | What Aris does with it |
| --- | --- |
| Microphone | hears you while you hold the talk key, in a hands-free conversation, and for its name if the wake word is on |
| Speech Recognition | turns speech into text on the Mac (on macOS 14 and 15, through Apple's servers for a language without an on-device model; an on-device Whisper model is an option) |
| Accessibility | finds and presses buttons and fields in other apps, types for you, reads the selection and the focused window |
| Screen Recording | sees the screen only when you point, circle or pick a window; Aris's own windows are always left out |
| Full Disk Access (optional) | reads Messages, Mail and Notes; never writes there |
| Desktop, Documents, Downloads | moves, converts and restores your files when you ask |
| Calendars, Reminders, Contacts | shows and edits events and to-dos, finds the person you name |
| Automation | controls Music, Spotify, Notes, Finder, Messages, Mail and the terminal Claude Code runs in, for what you ask |

## Brains

Pick the default in Settings › AI services; saying the name first ("ask Gemini …") picks one for that request.

| Brain | How to add it |
| --- | --- |
| **Claude Code** (recommended) | install [Claude Code](https://docs.anthropic.com/en/docs/claude-code), run `claude` once in Terminal and log in |
| **Codex** | install the [Codex CLI](https://github.com/openai/codex) and run `codex login` with your ChatGPT account |
| **Antigravity** (Gemini) | install Antigravity's CLI and run `agy` once to log in |
| **An API key** | OpenAI, Anthropic, Gemini API, OpenRouter, Groq, xAI, Mistral or DeepSeek, in Settings › AI services › API |
| **A local model** | run [Ollama](https://ollama.com) or [LM Studio](https://lmstudio.ai) on the Mac and pick it in the same list |
| **Anything OpenAI-compatible** | add its address, key and model in the same list |

Aris looks for the CLIs in `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin`. Keys stay in the macOS
Keychain. The voice is the Mac's own by default; ElevenLabs or OpenAI speech work with your key.

Optional: `Scripts/install-claude-hooks.py` (and `install-agent-hooks.py` for Codex and Gemini CLI) show your coding
sessions in the notch and let you answer Claude Code's permission prompts there. Both are dry runs until you pass
`--apply`, and both back up the file they change.

## Privacy

Your history, memory and keys stay on your Mac; your request goes only to the AI you pick (or nowhere, with a local
model).

- **Stays on your Mac**: history, memory notes, schedules, settings, skills and logs (in `~/.config/aris` and the
  app's container), the wake word, the end-of-turn model, the dictation dictionary and the Mac's on-device speech
  recognition.
  No server, no account, no analytics. The helper listens on `127.0.0.1` only, behind a token.
- **Goes to the AI you chose**: your request, the context it needs (the time, the app in front, what you selected or
  pointed at, the memory notes that apply) and the results of its steps, such as a message you asked it to read.
  That goes to the company behind your CLI or API under their terms, or stays on the Mac with a local model.
- **Other services, only when used**: weather, stocks, maps and currency lookups, a web page you ask about,
  ElevenLabs or OpenAI speech if you set a key, the speech recognition you choose (ElevenLabs Scribe, Soniox or
  OpenAI hear your turn's audio when you set a key; repairing what was heard sends the words to the quick-command
  model you picked), Apple's speech recognition servers on macOS 14 and 15 when your
  language has no on-device model (Aris says so once), and GitHub for the first-use downloads (Peekaboo, SkillSpector
  and its Python runtime, the Whisper model), for the update check (this repository's latest release, at launch and
  once a day) and for the star count on the last setup page.

## Safety model

Every step any brain wants to take goes through one gate in `aris-agent`. Reading runs without asking. Anything that
writes, sends, deletes, spends or automates another app shows a **confirm card** that says exactly what will happen
(who gets the message and its words, which file goes where) and waits for your yes; you can edit the values first.
A few things are never done (paying, wiping a disk, touching the system's protected places), and a command the gate
cannot read is treated as the riskiest kind. After you allow the same thing three times in a row, Aris offers to stop
asking; Settings lists and revokes those.

Text from outside (a web page, an e-mail, a message, a file, a skill) is **tainted**: it reaches the brain as fenced,
labelled data, and a turn that has read it can no longer act on its own. From then on even steps that normally run
need your yes, and nothing learned in that turn is trusted as your own words. Sends are confirmed one by one with the
exact text, and Aris checks the window is still the one on the card before it presses anything.

## Notes

- **Private Apple APIs.** Each is looked up at run time, with a public fallback where one exists:
  - AppKit's private glass settings on `NSGlassEffectView` (variant, content lensing, a custom path) and
    `_setHasActiveAppearance:` on the notch window, for the notch's look on macOS 26;
  - CoreGraphics' `CGSSpace*` and SkyLight's `SLSRemoveWindowsFromSpaces`, to keep the notch above full-screen apps
    and on the lock screen (with [SkyLightWindow](https://github.com/Lakr233/SkyLightWindow));
  - `_AXUIElementGetWindow`, to match an accessibility element to its window;
  - MediaRemote (through the bundled [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter)) for what
    is playing, and DisplayServices for the screen's brightness.

  Any macOS update can change or remove them, and they are why Aris can't be in the App Store.
- **Not notarized**: there is no Developer ID; see [Install](#install).
- No other app's code, artwork, sounds, fonts or prompts are included.
- Aris is not affiliated with Anthropic, OpenAI, Google or any provider it can talk to; their names belong to them
  and are shown only to say which brain is which.

## Build and test

```sh
./Scripts/build.sh                 # the app, aris-agent and aris-tools, assembled and signed into build/Aris.app
./Scripts/build.sh --agent-only    # only aris-agent and aris-tools (a minute; no Xcode project build)
bash Tests/run.sh                  # the test suite (about 400 files compiled; ends in ALL PASSED)
bash Tests/deploy-dry-tests.sh     # deploy.sh and the installers against a sandbox of fakes
```

The tests compile the Foundation-only parts of the app, the helper and the tools into one program and run them with
a throwaway home folder; they never touch your real data, preferences, permissions or the installed Aris.

## Credits

Third-party notices are in [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES) and [NOTICE](NOTICE).

## License

Aris is released under the [Apache License 2.0](LICENSE). Copyright 2026 Lumen.

Contributions are welcome; see [CONTRIBUTING.md](CONTRIBUTING.md). Please report security problems privately as
described in [SECURITY.md](SECURITY.md).
