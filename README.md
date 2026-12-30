# Nissling

<a href="https://macappindex.com/apps/nissling?ref=badge" target="_blank" title="Nissling on Mac App Index"><img src="https://macappindex.com/apps/nissling/badge.svg?theme=light&height=40" alt="Nissling on Mac App Index" width="160" height="40" /></a>

A free, open-source desktop companion for Apple silicon Macs. Nissling is an animated character that you chat with through a local model, with optional screen-aware thought bubbles that you control.

**Read this first:**

- **Apple silicon only** (M1 or later).
- **Needs [Ollama](https://ollama.com)** running on your Mac, with a model pulled. The setup window suggests `qwen2.5:3b`.
- **Not notarised.** Nissling is a free beta with an ad-hoc signature. macOS blocks it on first open. See [Install](#install) for the steps.
- **Not sandboxed.** It can read the data sources listed below, but only after you turn each one on and give macOS permission.
- **British.** UK English, and cloud spend in GBP.
- **The Rude tone swears.** New installs start on Mild, which is sarcastic and tells the model not to swear. A small model can still slip. You can pick Plain, Mild or Rude in Settings.
- **Tested only on macOS 27.2.1** (Apple silicon). The build allows macOS 14 or later, but no version before 27 is tested. Reports from older versions are welcome.
- **Spare-time support.** This is a hobby project. See [Support](#support).

![Three short chats with Nissling on the desktop, first as an egg, then as a dachshund, then as a black and white cat.](Media/nissling-demo.gif)

*The three characters: egg, dachshund and cat. Real answers from a local Ollama model, in the Mild tone.*

## What it does

| Area | What Nissling does |
|---|---|
| **Companion** | An animated character that wanders the desktop, reacts, talks and changes mood. |
| **Chat** | Chats through local Ollama models. Many requests are fixed rules that never reach a model. Optional cloud chat through OpenRouter (off by default). |
| **Memory** | After you choose a folder, such as your Obsidian vault, learns facts from chat and saves them as Markdown notes. You can edit or delete any note. |
| **Notes to your folder** | `note: …` adds a line to `Inbox.md`. Optional: a daily note, inbox triage, "save this page", a short profile of you, a daily memory tidy and a daily question about what to keep. |
| **Reminders and keep awake** | Ask in chat, for example "remind me at 3pm to call Sam" or "keep my Mac awake for 2 hours". |
| **Files and apps** | Optional. Finds files and apps by name (`/search`), and opens one after you say yes. Shows programs and links in Finder instead of opening them. |
| **Your scripts** | Optional. Runs scripts from its scripts folder (`/run` or the menu bar). It asks before it runs a new or changed script. A script runs with Nissling's permissions. |
| **Thought bubbles** | Optional comments about the front app and window title. Screen text, or a local vision model, only when you turn it on. |
| **Activity history** | Optional history of what you work on, which you can ask about in chat. Kept for 1, 7 or 30 days, with an optional archive as notes in your folder. |
| **Summaries** | Ask it to summarise selected text, the open file or a mail. |
| **Calendar** | Optional. Answers questions about your calendar. With a second switch, adds an event after you approve a draft. It never edits or deletes events. |
| **Mail** | Optional. Answers questions about your inbox, and can ask Mail to fetch new mail. Optional morning triage can also save reply drafts, flag messages and add to-dos to `Inbox.md`. |
| **Apple Notes and Safari history** | Optional. Ask about your notes (`/ask`) or the pages you visited. |
| **Lookups** | Optional weather, Wikipedia and Hacker News lookups from keyless public APIs. |
| **Mac health** | Optional alerts for high CPU, low disk space, low battery, memory pressure and heat. |
| **Listening** | Optional press-to-listen speech to text, on your Mac. |
| **Controls** | Apps, websites and window title words that it never watches, a permissions list, and settings export and import. |

**Planned:** history recall for Chrome and other Chromium browsers (Brave, Arc, Edge, Vivaldi, Opera), with a switch for each browser, off by default. It is not built yet.

## Install

1. Download `Nissling-<version>.dmg` and its `.sha256` file from [Releases](https://github.com/joejoerey-prog/nissling/releases).
2. Optional: check the download.

   ```sh
   shasum -a 256 -c Nissling-<version>.dmg.sha256
   ```

3. Open the disk image and drag Nissling to Applications.
4. Open Nissling. macOS blocks it, because it is not notarised. The message is titled **“Nissling” Not Opened** and says: *Apple could not verify “Nissling” is free of malware that may harm your Mac or compromise your privacy.* Click **Done**. If you see a button that moves it to the Bin, do not click it.
5. Open **System Settings > Privacy & Security**. Scroll down, find the message about Nissling, and click **Open Anyway**. Confirm with your password or Touch ID.

Use only Apple's Open Anyway button. Do not turn off Gatekeeper for the whole Mac.

6. Install [Ollama](https://ollama.com) and pull a model, for example:

   ```sh
   ollama pull qwen2.5:3b
   ```

The Get started window shows if Ollama and a model are ready.

**After an update.** If you use cloud chat, macOS can ask once for your login password so that Nissling can read its saved OpenRouter key. Choose **Always Allow**. This happens because each beta build has a new ad-hoc signature, and macOS treats it as a new app.

## Privacy

Nissling talks to the internet only in the cases below. Each one is off on a new install.

| What | Where it goes | When |
|---|---|---|
| Local chat, memory learning, comments | `127.0.0.1:11434` (Ollama on your Mac) | Always local |
| Cloud chat | `openrouter.ai` | Only after you turn it on (see below) |
| Web lookups | `en.wikipedia.org`, `hacker-news.firebaseio.com`, `geocoding-api.open-meteo.com`, `api.open-meteo.com` | Only when "Look things up on the web" is on and you ask a direct question |
| Weather bubble | `api.open-meteo.com` | Only when the weather switch is on. It checks on a timer. |

**Cloud chat (OpenRouter).** To turn it on, you accept a one-time disclosure, add your own OpenRouter key, set a monthly cap and a per-message cap in GBP, and pick a priced model. There are no default caps. Without both caps, cloud chat stays blocked. The key is stored in the macOS Keychain. Nissling refuses any message whose worst-case cost would pass a cap.

When cloud chat is on, your typed chat lines and any web lookup results go to OpenRouter. You do not confirm each message. Memory recall is not sent. Questions about mail, calendar, Notes, Safari history, the diary and the screen are kept local or refused. Memory learning and comments always use the local model.

Known limit: if memory learning is still running when you switch to cloud chat, the chat lines it learnt from may already have gone to OpenRouter.

**Data sources and permissions.** Each source is off by default.

| Source | macOS permission |
|---|---|
| Mail files | Full Disk Access, and Automation for Mail |
| Safari history | Full Disk Access |
| Apple Notes | Full Disk Access |
| Calendar | Full calendar access |
| Screen text | Screen Recording, and Accessibility for the focused item |
| Listening | Microphone and Speech Recognition |

Nissling does not send mail. It asks before it adds a calendar event. Some features write without a question each time, after you turn them on: for example, memory notes, daily notes, and the drafts, flags and to-dos from mail triage. Reminders and `note:` lines are saved when you type them.

## Build from source

Needs Xcode 27.1 on Apple silicon. There are no third-party packages.

```sh
xcodebuild -project Vexi.xcodeproj -scheme Vexi -configuration Debug \
  -destination 'platform=macOS,arch=arm64' build
```

The project, scheme and source folders still use the old code name, Vexi. The bundle ID is `com.joerey.vexi`, so you see "vexi" in some paths.

You do not need an Apple Developer account. The project uses an ad-hoc signature, so macOS can ask for permissions again after each new build.

## Tests

```sh
xcodebuild -project Vexi.xcodeproj -scheme Vexi \
  -destination 'platform=macOS,arch=arm64' \
  -resultBundlePath /tmp/Nissling-Unit-01.xcresult \
  -only-testing:VexiTests test
```

UI tests (`VexiUITests`) need a real Mac session and use fake services, so they never touch your settings, files or Ollama.

## Support

Nissling is a spare-time project. Report bugs and ask questions in [Issues](https://github.com/joejoerey-prog/nissling/issues). Replies can take days.

## Licence

MIT. See [LICENSE](LICENSE).
