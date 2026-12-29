<script lang="ts">
  import { tick } from 'svelte';
  import { useDemo } from '../demo.svelte';
  import Icon from '../Icon.svelte';
  import { AGENTS } from '../scripts';
  import { activityPreview, isBusy, runningDelegates, tokensLabel } from '../session';
  import { accentStyle } from './accents';

  const demo = useDemo();

  const newestFirst = $derived([...demo.sessions].sort((a, b) => b.lastActiveAt - a.lastActiveAt));
  const contextShare = (tokens: number, window: number) => `${Math.min(tokens / window, 1) * 100}%`;

  let list = $state<HTMLElement>();

  // Browsers drop focus from an element that is moved, which is what re-sorting does to the rows.
  $effect.pre(() => {
    void newestFirst;
    const focused = document.activeElement;
    if (!(focused instanceof HTMLElement) || !list?.contains(focused)) return;
    tick().then(() => {
      if (focused.isConnected && document.activeElement === document.body) focused.focus({ preventScroll: true });
    });
  });
</script>

<section aria-label="Sessions">
  <h3>Sessions</h3>
  <ul bind:this={list}>
    {#each newestFirst as session (session.provider)}
      <li class={{ hovered: demo.hovered === session.provider }}
        style={accentStyle(session.provider)}
        onpointerenter={() => { demo.hovered = session.provider; }}
        onpointerleave={() => { demo.hovered = null; }}
      >
        <button type="button" class="row" onclick={() => demo.openSession(session.provider)}>
          <span class={['marker', { spins: isBusy(session) && session.task !== 'waiting' }]}></span>
          <span class="about">
            <span class="title">{AGENTS[session.provider].project}</span>
            {#if activityPreview(session)}<span class="preview">{activityPreview(session)}</span>{/if}
          </span>
          <span class="bar"><span style:width={contextShare(session.contextTokens, AGENTS[session.provider].contextWindow)}></span></span>
          <span class="tokens">{tokensLabel(session.contextTokens)}</span>
        </button>
        <button type="button" class="remove" aria-label="Remove {AGENTS[session.provider].project}" onclick={() => demo.endSession(session.provider)}>
          <Icon name="trash" size={12} />
        </button>
        {#each runningDelegates(session) as delegate (delegate.id)}
          <button type="button" class="delegate" onclick={() => { demo.openSession(session.provider); demo.panel.openDelegateId = delegate.id; }}>
            <span aria-hidden="true">└</span><span class="marker spins"></span>{delegate.title}
          </button>
        {/each}
      </li>
    {/each}
  </ul>
</section>

<style>
  section {
    flex: 1;
    min-height: 0;
    border-top: 1px solid rgb(255 255 255 / 0.08);
  }

  h3 {
    margin: 0;
    padding: 8px 0;
    color: var(--app-text-secondary);
    font: 500 11px/14px var(--font-system);
  }

  ul {
    display: grid;
    gap: 2px;
    max-height: 200px;
    margin: 0;
    padding: 0;
    overflow-y: auto;
    list-style: none;
    scrollbar-width: none;
  }

  li {
    position: relative;
    border-radius: 6px;
  }

  li.hovered {
    background: rgb(255 255 255 / 0.08);
  }

  button {
    border: 0;
    background: none;
    color: inherit;
    text-align: left;
    cursor: pointer;
  }

  .row {
    display: flex;
    align-items: center;
    gap: 10px;
    width: 100%;
    min-height: 38px;
    padding: 4px 38px 4px 8px;
  }

  .marker {
    flex: none;
    display: grid;
    place-items: center;
    width: 12px;
    height: 12px;
    color: var(--accent);
    font: 700 12px/12px var(--font-system);
  }

  .marker::before {
    content: '';
    width: 5px;
    height: 5px;
    border-radius: 50%;
    background: currentColor;
  }

  .marker.spins::before {
    content: '·';
    width: auto;
    height: auto;
    background: none;
    animation: symbols 0.9s steps(1) infinite;
  }

  @keyframes symbols {
    0% { content: '·'; }
    16.6% { content: '✢'; }
    33.3% { content: '✳'; }
    50% { content: '∗'; }
    66.6% { content: '✻'; }
    83.3% { content: '✽'; }
  }

  @media (prefers-reduced-motion: reduce) {
    .marker.spins::before { animation: none; }
  }

  .about {
    display: grid;
    flex: 1;
    gap: 2px;
    min-width: 0;
  }

  .title,
  .preview {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .title {
    color: var(--app-text);
    font: 500 12px/15px var(--font-system);
  }

  .preview {
    color: var(--app-text-dim);
    font: 400 10px/13px var(--font-system);
  }

  .bar {
    flex: none;
    width: 34px;
    height: 3px;
    border-radius: 2px;
    background: rgb(255 255 255 / 0.15);
  }

  .bar span {
    display: block;
    height: 100%;
    border-radius: inherit;
    background: var(--app-text-secondary);
  }

  .tokens {
    margin-left: -4px;
    color: var(--app-text-secondary);
    font: 400 10px/13px var(--font-system);
    font-variant-numeric: tabular-nums;
  }

  .remove {
    position: absolute;
    top: 9px;
    right: 8px;
    display: grid;
    place-items: center;
    width: 20px;
    height: 20px;
    padding: 0;
    color: rgb(255 255 255 / 0.27);
  }

  .remove:hover,
  .remove:focus-visible {
    color: rgb(255 255 255 / 0.6);
  }

  .delegate {
    display: flex;
    align-items: center;
    gap: 6px;
    width: 100%;
    padding: 2px 8px 2px 23px;
    color: var(--app-text-secondary);
    font: 400 11px/16px var(--font-system);
  }

  .delegate > span:first-child {
    color: var(--app-text-dim);
  }
</style>
