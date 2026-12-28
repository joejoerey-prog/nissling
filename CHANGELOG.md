# Changelog

## Unreleased

- Diary answers and reminders are no longer sent to a cloud model.
- Ollama models that run in Ollama's cloud are no longer offered as local models.
- The release app no longer allows other programs to debug it.
- Nissling now asks you to approve a script before it first runs it, and again if the script changes.
- Nissling does not follow links planted in the memory folder.
- The index of your Apple Notes now stays in memory, and the old copy on disk is removed.
- Nissling talks to Ollama at 127.0.0.1 only.
- Chat and /search show apps, programs and links in Finder instead of opening them. Apps in your Applications folders still open.
- Questions about your "diary", such as "What is in my diary tomorrow?", now read your calendar.
- All-day events that last several days now show their first and last day.

## 0.9.0 (beta)

First public release.

- A desktop companion for Apple silicon Macs that chats through a local Ollama model.
- A "Get started" window on first run shows whether Ollama and a model are ready.
- Tone choice in Settings: Plain, Mild (the default) or Rude.
- "Check for updates" in Settings opens the releases page.
- Ad-hoc signed: macOS asks you to use "Open Anyway" the first time.
