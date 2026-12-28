<!-- sparkle-sign-warning:
IMPORTANT: This file was signed by Sparkle. Any modifications to this file requires updating signatures in appcasts that reference this file! This will involve re-running generate_appcast or sign_update.
-->
# Notchi 1.3.5

This release tells you before a usage limit runs out and when Claude Code or Codex is down, and clicking a session now takes you to its exact Ghostty tab, T3 Code thread or Rex pane.

## Usage

- Warns you from the notch when a limit has 20% or less left, once per limit until it resets. Turn it off with Warn When a Limit Is Low in Settings
- Shows when a limit will run out if that's before it resets, like "Out in 1h 31m"
- Marks how much of a limit's time has passed on the usage page, so you can see whether you're ahead of it
- Lists each model by name in the cost chart's tooltip instead of adding smaller ones up as "Other"
- No longer labels a Codex plan with only a 5-hour limit as "Weekly"

## Outages

- Shows when Claude Code or Codex is down or having problems: a dot on the usage ring, and a line in the panel that opens the status page

## Jumping to Sessions

- Opens the exact Ghostty tab or split. Needs Ghostty 1.4 or later, and macOS asks for permission the first time you have more than one tab or split open
- Opens the exact T3 Code thread
- Opens the exact Rex pane. Before, clicking a Rex session did nothing

## Sprites and Settings

- Shows Claude reading while it looks things up on the web
- Adds Hide in Full Screen, to hide notchi while a full-screen app or game is showing
- Adds Claude Haiku 5.5, Claude Sonnet 5.6, GPT-6 Luna and GPT-6.1 Terra to the mood analysis models

## Fixes

- Uses far less memory while reading large session logs for the cost history
- Shows costs for brand new models sooner, usually within an hour of their price being listed
- Marks failed tool calls as failed in the activity feed
