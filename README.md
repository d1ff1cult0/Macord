<div align="center">

<img src="assets/icon.png" alt="Macord's icon: a cord in the shape of an M" width="112">

# Macord

**A native Discord client for Apple silicon that stays out of your RAM.**

Servers, DMs, threads, forums, voice, video and screen sharing in a 3.5 MB app.<br>
AppKit and Liquid Glass. No browser inside.

[![CI](https://github.com/d1ff1cult0/Macord/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/d1ff1cult0/Macord/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/d1ff1cult0/Macord?include_prereleases&color=2a7f7f)](https://github.com/d1ff1cult0/Macord/releases)
![macOS 26 or later](https://img.shields.io/badge/macOS-26%2B-1d3b40)
![Swift 6.2](https://img.shields.io/badge/Swift-6.2-e8734f)

### [⬇ Download for Mac](https://github.com/d1ff1cult0/Macord/releases/latest/download/Macord.dmg)

[Memory](#memory) · [Features](#features) · [Install](#install) · [Build](#build-it-yourself) · [How it works](#how-it-stays-small) · [Status](#status)

<br>

<img src="assets/chat-dark.png" alt="A channel in Macord, with servers and channels on the left and members on the right" width="100%">

</div>

> [!WARNING]
> Macord isn't made or approved by Discord. Discord's terms don't allow third-party apps to use a normal account, and it can act against accounts that do. That's rare for people who just chat, but the risk is yours. Macord introduces itself to Discord by its own name.

## Memory

| | Memory | Processes |
| --- | ---: | ---: |
| Discord's own app, on the Mac this was written on | 1,051 MB | 8 |
| **Macord**, just opened | **48 MB** | 1 |
| **Macord**, after visiting a few servers | **52 MB** | 1 |
| **Macord**, after a lot of scrolling through pictures | **64 MB** | 1 |
| **Macord**, nine minutes of non-stop new messages | **54–85 MB** | 1 |

With nothing happening, it uses 0.0% CPU.

<details>
<summary>How this was measured</summary>

Macord: release build, `footprint` (the number Activity Monitor shows), connected to the mock server in this repository with 100 servers, 6,630 channels and 400 people. Discord: the resident memory of all its processes added up, with a real account in normal use. Those are two different measures and two different accounts, so read it as an order of magnitude, not a lab result. A window with nothing in it costs about 17 MB on macOS 26.

</details>

## Features

- **Messages:** Markdown, code with syntax colours, replies, edits, reactions, polls, stickers, GIFs, voice messages, spoilers, embeds, uploads by drag and drop, forwarding, pins and search.
- **Places:** servers, folders, categories, threads, forums, group DMs, message requests, friends and what they're up to.
- **Calls:** voice channels and private calls with end-to-end encryption, cameras, watching streams, and sharing a window or screen with its sound. Volume per person, echo and noise removal.
- **Bots:** slash commands, buttons, menus and forms.
- **Mac things:** notifications you can reply to, <kbd>⌘</kbd> <kbd>K</kbd> to go anywhere, light and dark, VoiceOver labels, your token in the Keychain.

<table>
  <tr>
    <td width="50%"><img src="assets/call.png" alt="A voice channel with a camera and a shared screen"><br><sub>Calls, with cameras and shared screens</sub></td>
    <td width="50%"><img src="assets/friends.png" alt="The friends page, with who is active now"><br><sub>Friends, and who's around</sub></td>
  </tr>
  <tr>
    <td colspan="2"><img src="assets/chat-light.png" alt="A channel in light mode"><br><sub>Light mode</sub></td>
  </tr>
</table>

## Install

You need a Mac with Apple silicon and macOS 26 or later.

1. [Download Macord.dmg](https://github.com/d1ff1cult0/Macord/releases/latest/download/Macord.dmg), open it and drag Macord to Applications.
2. Open it. macOS says it can't check the app, because Macord isn't signed with a paid Apple developer account.
3. Go to **System Settings › Privacy & Security**, scroll down and click **Open Anyway**. You only do this once per version.
4. Sign in by scanning the code with Discord on your phone. Discord may ask you to solve a captcha first. Macord never sees your password.

After an update, macOS may ask again whether Macord may use its Keychain item and the microphone, for the same reason.

## Build it yourself

Xcode isn't needed; the Command Line Tools with Swift 6.2 are enough.

```bash
git clone https://github.com/d1ff1cult0/Macord.git && cd Macord && scripts/bundle.sh
```

That puts `Macord.app`, a disk image and a zip in `dist/`.

To try it without an account, run the mock server in one terminal and the app in another:

```bash
swift run mockcord
```

```bash
MACORD_MOCK=localhost:8787 swift run Macord
```

And the self-tests, which include a complete encrypted call between simulated people on your own Mac:

```bash
swift build && .build/debug/Macord --selftest
```

## How it stays small

| | |
| --- | --- |
| **No browser** | Discord's app is a web page with a copy of Chromium around it. Macord draws text and pictures with the frameworks macOS has already loaded. |
| **Sign-in happens elsewhere** | The QR code and Discord's captcha run in a helper that quits when you're done. It's the only part that ever loads WebKit. |
| **JSON without objects** | Discord's sign-in data is several megabytes. Macord indexes it in mapped memory, takes what it needs and hands every page back. |
| **Rows get reused** | A channel with a million messages has a few dozen views. Only the last few channels stay in memory. |
| **Pictures at their real size** | They're decoded at the size they're shown, in a 12 MB cache, and the rest lives on disk. |
| **Codecs from macOS** | Opus, H.264, encryption and echo removal come with the system, and only load when you join a call. |
| **Malloc, packed tightly** | One switch in macOS's memory allocator saved a quarter. |

There are no third-party libraries. `Sources/Macord/Core` talks to Discord, `UI` draws, `Voice` does calls, `Media` pictures and sound.

## Status

> [!WARNING]
> **Signing in may not work right now.** Since December 2026, Discord ends logins within seconds when another client than the one that made them uses them. Versions 0.9.0 and 0.9.1 run into this, and people using other clients report being logged out of Discord elsewhere too. The next version asks for a login of its own instead. Macord always says it's Macord; it won't pose as Discord's app to get around this. If you get logged out, don't keep trying.

This is a beta. **Everything was built and tested against the mock server in this repository. It hasn't been checked against the real Discord yet.** Expect rough edges, and please [report them](https://github.com/d1ff1cult0/Macord/issues).

Not there yet: soundboard, activities and games in calls, server settings, stage moderation, Nitro shop things, and account settings like passwords and billing, which stay on discord.com. Nitro limits apply as usual.

## Privacy

Macord talks to Discord, to jsDelivr for emoji pictures, unless you pick Apple's emoji in Settings, and to hCaptcha when Discord asks for a captcha. It collects nothing and has no server of its own.

## Thanks

- Emoji by [Twemoji](https://github.com/jdecked/twemoji), © Twitter, Inc. and contributors, [CC-BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- The people who [document Discord's user API](https://docs.discord.food), and [Swiftcord](https://github.com/SwiftcordApp/Swiftcord), which showed a native client can be done.

Discord is a trademark of Discord Inc.
