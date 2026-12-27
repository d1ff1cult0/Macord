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

This is a beta. Signing in, servers, messages and member lists work with a real account. **Calls, screen sharing and notifications have only been tested against the mock server in this repository.** Expect rough edges, and please [report them](https://github.com/d1ff1cult0/Macord/issues).

Not there yet: soundboard, activities and games in calls, server settings, stage moderation, Nitro shop things, and account settings like passwords and billing, which stay on discord.com. Nitro limits apply as usual.

## Privacy

Macord talks to Discord, to jsDelivr for emoji pictures, unless you pick Apple's emoji in Settings, and to hCaptcha when Discord asks for a captcha. It collects nothing and has no server of its own.

## Thanks

- Emoji by [Twemoji](https://github.com/jdecked/twemoji), © Twitter, Inc. and contributors, [CC-BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- The people who [document Discord's user API](https://docs.discord.food), and [Swiftcord](https://github.com/SwiftcordApp/Swiftcord), which showed a native client can be done.

Discord is a trademark of Discord Inc.
