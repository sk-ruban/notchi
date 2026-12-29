<script lang="ts">
  import { prefersReducedMotion } from '../../lib/motion';
  import { useDemo } from '../demo.svelte';
  import Icon from '../Icon.svelte';
  import { AGENTS } from '../scripts';
  import { allDelegates, countEntries, DELEGATE_STATUS, elapsedLabel, isBusy, tokensLabel, type Session } from '../session';
  import FeedItems from './FeedItems.svelte';
  import QuestionCard from './QuestionCard.svelte';
  import WorkingLine from './WorkingLine.svelte';

  let { session }: { session: Session } = $props();

  const demo = useDemo();

  const CONTEXT_NEARLY_FULL = 0.8;
  const COPIED_MS = 1_200;

  const agent = $derived(AGENTS[session.provider]);
  const delegate = $derived(allDelegates(session).find(({ id }) => id === demo.panel.openDelegateId));
  const items = $derived(delegate?.feed ?? session.feed);
  const contextShare = $derived(session.contextTokens / agent.contextWindow);

  let feed = $state<HTMLElement>();
  let hasCopied = $state(false);
  let copiedTimer: ReturnType<typeof setTimeout> | undefined;

  // Follows the newest entry, like the app's feed.
  $effect(() => {
    void [countEntries(items), session.question];
    feed?.scrollTo({ top: feed.scrollHeight, behavior: prefersReducedMotion() ? 'auto' : 'smooth' });
  });

  async function copyBranch() {
    try {
      await navigator.clipboard.writeText(agent.branch);
    } catch {
      // The browser can refuse, and then nothing was copied.
      return;
    }
    hasCopied = true;
    clearTimeout(copiedTimer);
    copiedTimer = setTimeout(() => { hasCopied = false; }, COPIED_MS);
  }
</script>

<section class="activity" aria-label="{agent.name} activity">
  <header>
    {#if delegate}
      <span class="title">{delegate.title}</span>
      <span class="spacer"></span>
      <span class={delegate.status}>{DELEGATE_STATUS[delegate.status]}</span>
      <span>{elapsedLabel(delegate.startedAt, delegate.finishedAt ?? demo.now)}</span>
    {:else}
      <span class="dot"></span>
      <span class="title">{agent.project}</span>
      {#if demo.settings.showsBranch}
        <button type="button" class="branch" onclick={copyBranch} aria-label={hasCopied ? 'Copied!' : `Copy branch name ${agent.branch}`}>
          <Icon name="branch" size={11} weight={2.4} />{hasCopied ? 'Copied!' : agent.branch}
        </button>
        {#if agent.pullRequest}
          <span class="pull-request"><Icon name="pullRequest" size={11} weight={2.4} />#{agent.pullRequest}</span>
        {/if}
      {/if}
      <span class="spacer"></span>
      <span class={['context', { 'nearly-full': contextShare >= CONTEXT_NEARLY_FULL }]}>
        <span class="context-label">{tokensLabel(session.contextTokens)} / {tokensLabel(agent.contextWindow)} context</span>
        <svg viewBox="0 0 14 14" width="14" height="14" fill="none" stroke-width="2" aria-hidden="true">
          <circle cx="7" cy="7" r="6" stroke="rgb(255 255 255 / 0.15)" />
          <circle cx="7" cy="7" r="6" stroke="currentColor" stroke-linecap="round" pathLength="100" stroke-dasharray="{contextShare * 100} 100" transform="rotate(-90 7 7)" />
        </svg>
      </span>
      <span class="mode" style:color={agent.mode.color}>{agent.mode.label}</span>
    {/if}
  </header>

  <div class="feed" bind:this={feed}>
    {#if session.prompt && !delegate}
      {#key session.promptedAt}<p class="bubble">{session.prompt}</p>{/key}
    {/if}
    <FeedItems {items} provider={session.provider} />
    {#if session.question}
      <QuestionCard
        question={session.question}
        isReadOnly={session.provider === 'codex'}
        onanswer={(answer) => demo.answer(session.provider, answer)}
      />
    {/if}
  </div>

  {#if delegate ? delegate.finishedAt === null : isBusy(session)}
    <WorkingLine
      task={delegate ? 'working' : session.task}
      verb={session.verb}
      elapsed={elapsedLabel(delegate?.startedAt ?? session.promptedAt, demo.now)}
      color="var(--accent)"
    />
  {/if}
</section>

<style>
  .activity {
    display: flex;
    flex: 1;
    flex-direction: column;
    min-height: 0;
    border-top: 1px solid rgb(255 255 255 / 0.08);
  }

  header {
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 8px 0 10px;
    color: var(--app-text-secondary);
    font: 500 11px/14px var(--font-system);
    white-space: nowrap;
  }

  .title {
    overflow: hidden;
    text-overflow: ellipsis;
  }

  .dot {
    flex: none;
    width: 5px;
    height: 5px;
    border-radius: 50%;
    background: var(--accent);
  }

  .branch,
  .pull-request {
    display: flex;
    align-items: center;
    gap: 3px;
    padding: 0;
    border: 0;
    background: none;
    color: var(--app-branch);
    font: inherit;
  }

  .branch {
    cursor: pointer;
  }

  .pull-request {
    color: var(--app-pull-request);
  }

  .spacer {
    flex: 1;
  }

  .success { color: var(--app-green); }
  .error { color: var(--app-red); }

  .context {
    display: flex;
    align-items: center;
    gap: 5px;
    font-variant-numeric: tabular-nums;
  }

  .context.nearly-full {
    color: var(--app-amber);
  }

  .context:not(:hover) .context-label {
    display: none;
  }

  .feed {
    flex: 0 1 auto;
    overflow-y: auto;
    min-height: 0;
    scrollbar-width: none;
  }

  .bubble {
    width: fit-content;
    max-width: 88%;
    margin: 0 0 8px auto;
    padding: 10px 14px;
    border-radius: 18px;
    background: var(--app-blue);
    color: #fff;
    font: 400 13px/16px var(--font-system);
    overflow-wrap: anywhere;
    display: -webkit-box;
    -webkit-box-orient: vertical;
    -webkit-line-clamp: 3;
    line-clamp: 3;
    overflow: hidden;
    transform-origin: bottom right;
    animation: send 0.28s cubic-bezier(0.2, 0.9, 0.3, 1.1);
  }

  @keyframes send {
    from { opacity: 0; scale: 0.8; translate: 0 8px; }
  }
</style>
