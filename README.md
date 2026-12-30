# Notchi

A macOS notch companion that reacts to Claude Code and Codex activity in real-time.

[![Download for macOS](assets/download-macos.svg)][dmg]

https://github.com/user-attachments/assets/e417bd40-cae8-47c0-998a-905166cf3513

## What it does

- Reacts to Claude Code and Codex events in real-time (thinking, working, permission requests, compaction, errors, completions)
- Analyzes prompt sentiment via Anthropic or OpenAI APIs to show emotions (happy, elated, sad, neutral, sob)
- Click to expand and see session time and usage quota
- Tracks daily cost and token usage over the last 30 days, 90 days or year, per provider or combined, and keeps the history after the agents delete their logs
- Supports multiple concurrent sessions, each with its own mascot from the Claude or Codex sprite family
- Shows running subagents as mini mascots beside their parent, and lets you click into each one's activity
- Follows [T3 Code](https://github.com/pingdotgg/t3code) threads that run on another Mac, and counts what their agents use and spend
- Sound effects for events with support for importable custom sounds (optional, auto-muted when terminal is focused)
- Available in English, 日本語, 简体中文 / 繁體中文, 한국어, and Tiếng Việt (follows your system language)
- Auto-updates via Sparkle

## Requirements

- macOS 15.0+ (Sequoia)
- MacBook with notch
- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) and/or [Codex](https://openai.com/codex/) installed

## Install

1. [Download the latest DMG][dmg] (all versions are on the [releases page](https://github.com/sk-ruban/notchi/releases))
2. Open the DMG and drag Notchi to Applications
3. Launch Notchi, it auto-installs Claude Code and Codex hooks on first launch (whichever are present)
4. If a macOS keychain popup appears asking for access (used for API usage stats), click **Always Allow** so it won't prompt again

   <img src="assets/keychain-popup.png" alt="Keychain access popup" width="450">

5. *(Optional)* Click the notch to expand → open Settings → paste your Anthropic or OpenAI API key. This enables sentiment analysis of your prompts so the mascot reacts emotionally

   <img src="assets/emotion-settings.png" alt="Emotion analysis settings" width="400">

6. Start using Claude Code or Codex and watch Notchi react
7. Track usage by clicking on the usage bar

   <img src="assets/usage-dashboard.png" alt="Usage dashboard with cost chart and quota bars" width="450">

### Finish Codex setup

If Codex shows **Needs Approval**, open **Settings → Agent Hooks → Codex**.

<img src="assets/codex-setup.png" alt="Codex hook approval setup in Notchi" width="400">

Click **Open in Terminal**, enter `/hooks` and approve `notchi-codex-hook.sh` under **SessionStart**, **UserPromptSubmit** and **Stop**. Then **start a new Codex chat and send a message**.

### Follow T3 Code on another Mac

If your agents run on another Mac through T3 Code, Notchi can show their threads on this one, and count their usage and costs with this Mac's:

1. On the Mac your agents run on, run this in Terminal or in the terminal of a T3 Code thread there. If that Mac has T3 Code without its app, use `t3` in place of `~/.t3/bin/t3`

   ```bash
   cd ~ && ~/.t3/bin/t3 pair --label Notchi --ttl 15m --scope orchestration:read --scope diagnostics:read | grep Token
   ```

2. In Notchi on this Mac, open **Settings → Providers → T3 Code** and enter the code it prints with that Mac's name or IP address on your network or Tailscale, such as `mac-mini`. The code works once, for 15 minutes
3. To include costs, open **Settings → Providers** in T3 Code, choose the other Mac, and turn on **Show in Usage** for each agent

Clicking a mascot opens its thread in T3 Code on this Mac, so that app has to be connected to the other Mac too. Notchi can read your threads but not change them, so answer questions and approvals in T3 Code. A Claude account you use on both Macs shows once on the usage page.

## How it works

```
Claude Code / Codex --> Hooks (shell scripts) --> Unix Socket --> Event Parser --> State Machine --> Animated Sprites
```

Notchi registers shell script hooks with Claude Code and Codex on launch. When either agent emits events (tool use, thinking, prompts, permission requests, compaction, session start/end), the hook script sends JSON payloads to a Unix socket. The app parses these events, runs them through a state machine that maps to sprite animations (idle, working, reading, sleeping, compacting, waiting), and uses Anthropic or OpenAI to analyze user prompt sentiment for emotional reactions.

Each session gets its own sprite on the grass island, drawn from the Claude or Codex sprite family depending on which agent it came from. Clicking expands the notch panel to show a live activity feed, session info, and Claude/Codex usage stats. Subagents get a smaller sprite beside their parent and their own activity feed.

## Contributing

If you have any bugs, ideas, or would like to contribute through pull requests, please check out [Contributing to Notchi](CONTRIBUTING.md).

## Support

Notchi is free and open source. If it's useful to you, you can [sponsor development](https://github.com/sponsors/sk-ruban), which helps cover the Apple Developer account that keeps builds signed and notarized.

## Community Ports

- [notchi-for-windows](https://github.com/AptatoX/notchi-for-windows) by [@AptatoX](https://github.com/AptatoX), a community-made Windows port of Notchi
- [pixel-companion](https://github.com/Emi-Dz/pixel-companion) by [@Emi-Dz](https://github.com/Emi-Dz), a community-made Windows desktop companion inspired by Notchi

## Credits

- [Claude Island](https://github.com/farouqaldori/claude-island): design inspiration for the app
- [Readout](https://readout.org): design inspiration for [notchi.app](https://notchi.app)
- [Aseprite](https://www.aseprite.org/): sprite design

## License

GPL-3.0-only. See [LICENSE](LICENSE).

[dmg]: https://github.com/sk-ruban/notchi/releases/download/v1.3.5/Notchi-1.3.5.dmg
