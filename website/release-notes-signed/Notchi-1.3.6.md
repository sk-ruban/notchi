<!-- sparkle-sign-warning:
IMPORTANT: This file was signed by Sparkle. Any modifications to this file requires updating signatures in appcasts that reference this file! This will involve re-running generate_appcast or sign_update.
-->
# Notchi 1.3.6

This release follows your T3 Code threads on another Mac, keeps your cost history for good, and lets you pick a color for each session. It also fixes Codex usage being counted more than once.

## T3 Code on Another Mac

- Shows T3 Code threads running on another Mac, each with its own mascot, and tells you when one needs you. Pair under Settings → Providers → T3 Code
- Adds the other Mac's Claude limits and its Claude and Codex costs to your usage page

## Usage and Cost

- Keeps your cost history for good, even after Claude Code deletes its logs. Click the 30d total above the chart to see 90 days or a year
- Counts Codex usage correctly. It was often counted about twice, so expect your Codex costs to drop after this update
- Shows the right day's numbers when you hover over a bar in the cost chart

## Sessions and Sprites

- Click a session's dot to give it a color. Its mascot and subagents take the same color
- Shows when Devin is waiting for your approval or an answer
- Shows Devin's mood while it works and waits, and shows it reading while it fetches a web page
- Makes the mini Notchis a quarter bigger
- Gives Claude's reading sprite a clearer face and book

## Setup

- Approves Notchi's Codex hooks with one click in Settings, instead of in the terminal
- Says when Apple's developer tools are missing, which stops sessions from showing up, and offers to install them
- Keeps your place in Settings for five minutes when you leave to get a code or key

## Fixes

- Clicking the mascot in the closed notch opens its session again, instead of the list
- Restarting Notchi no longer undoes your Codex hook approvals when another tool has added hooks too
- No longer shows "Not Verified" for Codex because of a warning about another tool's hook
- Removes a stray line above Codex's head
