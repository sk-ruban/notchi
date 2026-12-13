<!-- sparkle-sign-warning:
IMPORTANT: This file was signed by Sparkle. Any modifications to this file requires updating signatures in appcasts that reference this file! This will involve re-running generate_appcast or sign_update.
-->
# Notchi 1.3.4

This release groups T3 Code delegates under the chat that started them, shows your extra usage budget in the collapsed ring, and adds settings for haptics and for sounds while a terminal is in front.

## T3 Code

- Groups T3 Code delegates under the chat that started them, each with its own title, instead of listing them as separate sessions
- Shows each delegate as a mini Notchi beside its parent on the island
- Keeps a parent chat in the list as "Waiting on subagents" while its delegates are still running
- Chimes only when a chat hands back its final result, not when a delegate finishes or the chat stops to wait for one
- No longer shows T3 Code's "Note: Stop on this thread…" text as a session's last prompt

## Usage

- Shows the extra usage budget in the collapsed ring once your Claude session limit is used up and you are on extra usage
- Lines up the account name and the All chip in the Claude account picker

## Settings

- Adds Quiet When Terminal Is Focused. Turn it off to hear finished replies chime while a terminal is in front
- Adds Haptic Feedback, to turn off trackpad haptics
