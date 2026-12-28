<!-- sparkle-sign-warning:
IMPORTANT: This file was signed by Sparkle. Any modifications to this file requires updating signatures in appcasts that reference this file! This will involve re-running generate_appcast or sign_update.
-->
# Notchi 1.3.3

This release shows subagents as mini Notchis, brings Devin cloud sessions and their spend into notchi, and makes the notch sprite far lighter on CPU, with a round of fixes.

## Subagents

- Shows running subagents from Claude, Codex and Devin as mini Notchis beside their parent, each with its own state. Up to three show, plus a "+N" badge
- Gives each subagent one card in the activity feed with its current action, status and running time. Click it to see that subagent's own activity
- A subagent finishing no longer puts its parent to idle mid-turn or drops a parallel subagent's permission prompt

## Devin Cloud

- Follows sessions running on Devin's servers: connect with a personal access token in Settings → Providers → Devin Cloud
- Shows Devin cloud spend in the usage panel's Devin tab and on the All tab
- Names Devin's modes the way Devin does: Agent, Fast Ultra, and Preview for research-preview agents

## Usage and Cost

- Adds a Reload button to the Claude usage bar, shown on hover, for when you switch Claude accounts with `/login`
- Says to open Claude Code in a terminal when the stored token is stale, which is what refreshes it
- No longer counts a reply twice when a session is resumed or forked

## Island and Sessions

- Shows at most 5 sprites on the island, down from 7. The "+N" pill counts the rest
- Shows a session's name right away for sessions that were already running when notchi launched
- Keeps a prompt bubble readable when it ends in one very long word

## Performance

- Plays the notch sprite with Core Animation, cutting notchi's everyday CPU use from about 9% to under 1%

## Fixes

- Shows commands from current Codex versions in the activity feed again
- Codex setup now names the hook to approve, `notchi-codex-hook.sh`, under each event
- The mood analysis key and Devin Cloud token can be cleared in one click, and a new mood analysis key is checked on its own
