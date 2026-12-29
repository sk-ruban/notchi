<script lang="ts">
  import { useDemo } from '../demo.svelte';
  import { keepFocus } from '../focus';
  import Icon from '../Icon.svelte';
  import { currentMood } from '../mood';
  import type { Task } from '../sprites';
  import Sprite from '../Sprite.svelte';
  import { arrive, leave } from '../transitions';
  import { accentStyle } from './accents';
  import ActivityPage from './ActivityPage.svelte';
  import Island from './Island.svelte';
  import SessionsPage from './SessionsPage.svelte';
  import SettingsPage from './SettingsPage.svelte';
  import UsageBar from './UsageBar.svelte';
  import UsagePage from './UsagePage.svelte';
  import UsageRing from './UsageRing.svelte';

  const demo = useDemo();
  const { panel, settings } = demo;

  const RESETS_IN = '2h 14m';
  /** Drawn a little lower in their frames, so the app lifts them to stand level with the rest. */
  const GROUNDED = new Set<Task>(['idle', 'sleeping', 'compacting']);

  const provider = $derived(demo.current?.provider ?? 'claude');
  const shows = $derived({
    island: settings.showsIsland && !panel.showsSettings,
    content: !panel.isActivityHidden || panel.showsSettings || panel.showsUsage || !settings.showsIsland,
  });

  const PAGE_SWAP = { from: { x: -18, blur: 10, duration: 220, delay: 40 }, to: { x: -10, blur: 8, duration: 140 } };
  const SETTINGS_SWAP = { from: { x: 22, blur: 12, duration: 220, delay: 50 }, to: { x: 10, blur: 8, duration: 140 } };

  let notch: HTMLElement;

  function onkeydown(event: KeyboardEvent) {
    if (event.key !== 'Escape' || !panel.isOpen) return;
    demo.closePanel();
    // Nothing is in focus after opening it with a click, and closing it still leads back to the notch.
    keepFocus(event, notch);
  }
</script>

<svelte:window {onkeydown} />

<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -- only follows presses on the controls inside -->
<div
  bind:this={notch}
  class={['notch', { open: panel.isOpen, short: panel.isOpen && !shows.content, warning: !panel.isOpen && demo.headsUp, asleep: !demo.latest && !demo.launch.greets }]}
  data-terrain={settings.terrain}
  data-island={shows.island ? '' : undefined}
  style={accentStyle(provider)}
  onclickcapture={(event) => keepFocus(event)}
  onkeydowncapture={(event) => keepFocus(event)}
>
  {#if demo.launch.glows && !panel.isOpen}<span class="glow" out:leave={{ duration: panel.isOpen ? 80 : 1500 }}></span>{/if}

  <div class="shape">
    {#if panel.isOpen}
      {#if shows.island}
        <div class="strip" out:leave|global={{ duration: 160 }}><Island /></div>
      {/if}

      <div class="content" in:arrive|global={{ y: -12, duration: 220, delay: 80 }} out:leave|global={{ y: -6, duration: 120 }}>
        {#if shows.content}
          <div class="pages">
            {#if demo.page === 'settings'}
              <div class="page settings" in:arrive={SETTINGS_SWAP.from} out:leave={SETTINGS_SWAP.to}><SettingsPage /></div>
            {:else if demo.page === 'usage'}
              <div class={['page', { 'below-island': shows.island }]} in:arrive={PAGE_SWAP.from} out:leave={PAGE_SWAP.to}><UsagePage /></div>
            {:else if demo.page === 'sessions'}
              <div class={['page', { 'below-island': shows.island }]} in:arrive={PAGE_SWAP.from} out:leave={PAGE_SWAP.to}><SessionsPage /></div>
            {:else if demo.current?.prompt}
              <div class={['page', { 'below-island': shows.island }]} in:arrive={PAGE_SWAP.from} out:leave={PAGE_SWAP.to}><ActivityPage session={demo.current} /></div>
            {:else}
              <div class={['page empty', { 'below-island': shows.island }]} in:arrive={PAGE_SWAP.from} out:leave={PAGE_SWAP.to}>
                <p>Waiting for activity<span>Start Claude Code, Codex or Devin to begin tracking</span></p>
              </div>
            {/if}
          </div>
        {/if}
        {#if demo.page !== 'usage' && demo.page !== 'settings'}
          <UsageBar percent={demo.limits[provider].session} resetsIn={RESETS_IN} onopen={() => demo.openUsage(provider)} />
        {/if}
      </div>

      <div class="controls" in:arrive|global={{ y: -8, duration: 200, delay: 120 }} out:leave|global={{ y: -4, duration: 100 }}>
        {#if demo.canGoBack}
          <button type="button" class="back" onclick={demo.goBack}><Icon name="chevronLeft" size={14} weight={2.5} />Back</button>
        {:else}
          {@render pin()}
          <button type="button" class="round" aria-label={settings.isMuted ? 'Unmute' : 'Mute'} onclick={demo.toggleMute}>
            <Icon name={settings.isMuted ? 'bellOff' : 'bell'} size={17} />
          </button>
        {/if}
        <span class="spacer"></span>
        {#if panel.showsSettings}
          {@render pin()}
        {:else}
          <button type="button" class="round" aria-label="Settings" onclick={demo.openSettings}><Icon name="gear" size={17} /></button>
        {/if}
        <button type="button" class="round" aria-label="Close" onclick={demo.closePanel}><Icon name="close" size={17} /></button>
      </div>

      {#if shows.island}
        <button
          type="button"
          class="collapse"
          aria-label={panel.isActivityHidden ? 'Show activity' : 'Hide activity'}
          out:leave|global={{ duration: 100 }}
          onclick={() => { panel.isActivityHidden = !panel.isActivityHidden; }}
        >
          <Icon name={panel.isActivityHidden ? 'chevronDown' : 'chevronUp'} size={14} weight={2.4} />
        </button>
      {/if}
    {/if}

    {#if !panel.isOpen}
      <button type="button" class="closed" aria-expanded="false" aria-label="Open Notchi" onclick={demo.openPanel} out:leave|global={{ blur: 5, duration: 70 }} in:arrive|global={{ blur: 5, duration: 90, delay: 60 }}>
        {#if demo.latest}
          <span class="ring"><UsageRing percent={demo.limits[demo.latest.provider].session} /></span>
          {#if !demo.headsUp}
            <span class={['mascot', { grounded: GROUNDED.has(demo.latest.task) }]}>
              <Sprite provider={demo.latest.provider} task={demo.latest.task} mood={currentMood(demo.latest.mood)} size={32} place="notch" />
            </span>
          {/if}
        {:else if demo.launch.greets === 'waving'}
          <span class="mascot waving"><Sprite provider="claude" task="waving" size={32} place="notch" /></span>
        {/if}
        {#if demo.headsUp}
          <span class="heads-up" in:arrive={{ y: -12, duration: 220, delay: 80 }}>
            <Sprite provider={demo.headsUp.provider} task="waiting" mood="sad" size={32} place="notch" />
            <span><strong>{demo.headsUp.percentLeft}% of your session left</strong>Resets in {RESETS_IN}</span>
          </span>
        {/if}
      </button>
    {/if}
  </div>

  <span class="flare left"></span>
  <span class="flare right"></span>
  <span class="hardware" aria-hidden="true"></span>
</div>

{#snippet pin()}
  <button type="button" class="round" aria-label={panel.isPinned ? 'Unpin panel' : 'Pin panel'} aria-pressed={panel.isPinned} onclick={() => { panel.isPinned = !panel.isPinned; }}>
    <Icon name="pin" size={17} isFilled={panel.isPinned} />
  </button>
{/snippet}

<style>
  .notch {
    --flare: 6px;
    --flare-open: 19px;
    --radius: 14px;
    /* The physical notch, and the ears that grow out of it while a session is running. */
    --cutout: 185px;
    --width: calc(var(--cutout) + 64px);
    --height: 38px;
    --move: var(--spring-close);
    --island-height: 154px;
    --surface: #000;
    --shadow: 0 0 0 transparent;

    /* Sized by the screen, not by this element, so the pages never reflow while it grows. */
    --content-width: min(402px, 100cqw - 38px);
    --focus-color: #fff;

    position: absolute;
    top: 0;
    left: 50%;
    z-index: 1000;
    width: min(var(--width), 100cqw - 2 * var(--flare));
    height: var(--height);
    translate: -50%;
    color: var(--app-text);
    transition: width var(--move), height var(--move);
  }

  .asleep:not(.open) {
    --width: var(--cutout);
  }

  .notch:not(.open):has(.closed:is(:hover, :focus-visible)) {
    --width: calc(var(--cutout) + 79px);
    --height: 43px;
    --move: var(--spring-hover);
    --shadow: 0 2px 9px rgb(0 0 0 / 0.3);
  }

  .asleep:not(.open):has(.closed:is(:hover, :focus-visible)) {
    --width: calc(var(--cutout) + 15px);
  }

  .warning,
  .notch.warning:has(.closed:is(:hover, :focus-visible)) {
    --width: 276px;
    --height: 90px;
    --radius: 24px;
    --move: var(--spring-open);
    --shadow: 0 3px 12px rgb(0 0 0 / 0.5);
  }

  .open {
    --flare: var(--flare-open);
    --radius: 24px;
    --width: 402px;
    --height: 438px;
    --move: var(--spring-open);
    --shadow: 0 4px 16px rgb(0 0 0 / 0.55);
  }

  .open[data-island] { --surface: #77c3a1; }
  .open[data-island] :is(.strip, .controls, .collapse) { --focus-color: #000; }
  .open[data-island][data-terrain='water'] { --surface: #4878d8; }
  .open[data-island][data-terrain='ground'] { --surface: #908870; }

  .short {
    --height: 205px;
    --move: var(--spring-hide);
  }

  .shape {
    position: absolute;
    inset: 0;
    overflow: hidden;
    border-radius: 0 0 var(--radius) var(--radius);
    background: #000;
    /* Not a drop-shadow filter, which would be redrawn on every sprite frame inside. */
    box-shadow: var(--shadow);
    transition: border-radius var(--move), box-shadow 0.2s;
  }

  /* The screen's edge curves into the notch, so its top corners flare outward. */
  .flare {
    position: absolute;
    top: 0;
    width: var(--flare);
    height: var(--flare);
    transition: width var(--move), height var(--move), color 0.16s;
    color: var(--surface);
  }

  .left {
    right: 100%;
    background: radial-gradient(circle at 0 100%, transparent calc(var(--flare) - 0.5px), currentColor var(--flare));
  }

  .right {
    left: 100%;
    background: radial-gradient(circle at 100% 100%, transparent calc(var(--flare) - 0.5px), currentColor var(--flare));
  }

  /* The physical cutout stays black over whatever the panel draws behind it. */
  .hardware {
    position: absolute;
    top: 0;
    left: 50%;
    width: var(--cutout);
    height: 37px;
    border-radius: 0 0 11px 11px;
    background: #000;
    translate: -50%;
    pointer-events: none;
  }

  .hardware::before {
    content: '';
    position: absolute;
    top: 14px;
    left: 50%;
    width: 9px;
    height: 9px;
    border-radius: 50%;
    background: radial-gradient(circle at 40% 35%, #26304a 0 18%, #0d1220 45%, #06070b 70%);
    translate: -50%;
  }

  .glow {
    position: absolute;
    inset: -14px -4px 2px;
    border-radius: 0 0 20px 20px;
    background: conic-gradient(from var(--turn), #ff8a5c, #ffd166, #7ee0b5, #6fb6ff, #b18cff, #ff7ac0, #ff8a5c);
    filter: blur(9px);
    animation: turn 6s linear infinite, bloom 1s ease-out;
  }

  @keyframes turn {
    to { --turn: 360deg; }
  }

  @keyframes bloom {
    from { opacity: 0; }
  }

  .closed {
    position: absolute;
    inset: 0;
    width: 100%;
    padding: 0;
    border: 0;
    background: none;
    border-radius: 0 0 var(--radius) var(--radius);
    color: inherit;
    cursor: pointer;
    --focus-gap: -3px;
  }

  .ring {
    position: absolute;
    top: 9px;
    left: 6px;
    transform-origin: bottom;
    transition: scale var(--spring-hover), translate var(--spring-hover);
    animation: slide-in 0.4s cubic-bezier(0.2, 0.9, 0.3, 1) backwards;
    --from: 30px;
  }

  .mascot {
    position: absolute;
    top: 1px;
    right: 2px;
    transform-origin: bottom;
    transition: scale var(--spring-hover), translate var(--spring-hover);
    animation: slide-in 0.4s cubic-bezier(0.2, 0.9, 0.3, 1) backwards;
    --from: -30px;
  }

  @keyframes slide-in {
    from { opacity: 0; translate: var(--from); }
  }

  .mascot.grounded {
    top: -2px;
  }

  .mascot.waving {
    right: -3px;
    scale: 1.2;
    animation: none;
  }

  .closed:hover .ring { translate: 1px 3px; scale: 1.08; }
  .closed:hover .mascot { translate: -1px 4px; scale: 1.08; }

  .heads-up {
    position: absolute;
    top: 38px;
    left: 8px;
    display: flex;
    align-items: center;
    gap: 10px;
    height: 46px;
    text-align: left;
    white-space: nowrap;
    font: 400 11px/15px var(--font-system);
    color: var(--app-text-secondary);
  }

  .heads-up strong {
    display: block;
    color: var(--app-text);
    font: 600 13px/17px var(--font-system);
  }

  .warning .ring {
    top: 10px;
    left: 14px;
  }

  .strip {
    position: absolute;
    inset: 0 0 auto;
    height: var(--island-height);
  }

  .short .strip {
    height: calc(var(--height) - 48px);
  }

  .content {
    position: absolute;
    top: 38px;
    bottom: 12px;
    left: calc(50% - var(--content-width) / 2);
    display: flex;
    flex-direction: column;
    justify-content: flex-end;
    width: var(--content-width);
    padding: 0 12px 5px;
    pointer-events: none;
  }

  .content > :global(*) {
    pointer-events: auto;
  }

  .content > .pages {
    display: grid;
    grid-template-columns: minmax(0, 1fr);
    flex: 1;
    min-height: 0;
    pointer-events: none;
  }

  .page {
    display: flex;
    flex-direction: column;
    grid-area: 1 / 1;
    min-width: 0;
    min-height: 0;
    padding-bottom: 6px;
    pointer-events: auto;
  }

  .page.below-island {
    margin-top: 116px;
  }

  .page.settings {
    margin-inline: -12px;
  }

  .page.empty {
    place-content: center;
    align-items: center;
  }

  .empty p {
    margin: 0;
    color: var(--app-text-secondary);
    font: 500 14px/18px var(--font-system);
    text-align: center;
  }

  .empty span {
    display: block;
    margin-top: 6px;
    color: var(--app-text-dim);
    font: 400 12px/16px var(--font-system);
  }

  .controls {
    position: absolute;
    top: 4px;
    left: calc(50% - var(--content-width) / 2);
    display: flex;
    gap: 8px;
    align-items: center;
    width: var(--content-width);
    padding: 0 8px;
  }

  .spacer {
    flex: 1;
  }

  .round {
    display: grid;
    place-items: center;
    width: 32px;
    height: 32px;
    padding: 0;
    border: 0;
    border-radius: 50%;
    background: rgb(255 255 255 / 0.04);
    color: rgb(255 255 255 / 0.7);
    cursor: pointer;
  }

  [data-island] .round,
  [data-island] .back,
  [data-island] .collapse {
    color: rgb(255 255 255 / 0.85);
  }

  .round:hover {
    background: rgb(255 255 255 / 0.12);
  }

  .back {
    display: flex;
    align-items: center;
    gap: 3px;
    height: 32px;
    padding: 0 7px;
    border: 0;
    background: none;
    color: rgb(255 255 255 / 0.7);
    font: 500 12px/16px var(--font-system);
    cursor: pointer;
  }

  .collapse {
    position: absolute;
    top: calc(var(--island-height) - 30px);
    right: 10px;
    padding: 7px;
    border: 0;
    background: none;
    cursor: pointer;
  }

  /* Leaves room for the panel's buttons on both sides. */
  @container screen (width < 440px) {
    .notch { --cutout: 156px; }
  }

  @property --turn {
    syntax: '<angle>';
    inherits: false;
    initial-value: 0deg;
  }

  @media (prefers-reduced-motion: reduce) {
    .notch, .shape, .flare, .ring, .mascot { transition: none; animation: none; }
  }
</style>
