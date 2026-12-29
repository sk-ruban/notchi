<script lang="ts">
  import { useDemo } from '../demo.svelte';
  import Icon from '../Icon.svelte';
  import { DELEGATE_STATUS, elapsedLabel, type Delegate, type FeedItem } from '../session';
  import type { Provider } from '../sprites';
  import Sprite from '../Sprite.svelte';

  let { items, provider }: { items: FeedItem[]; provider: Provider } = $props();

  const demo = useDemo();

  const duration = ({ startedAt, finishedAt }: Delegate) => elapsedLabel(startedAt, finishedAt ?? demo.now);
</script>

{#each items as item (item.id)}
  {#if item.kind === 'tool'}
    <div class="tool">
      <p class="name">
        <span class="dot {item.status}"></span>
        {item.name}
        {#if item.status !== 'running'}
          <span class="status {item.status}">{item.status === 'success' ? 'Completed' : 'Failed'}</span>
        {/if}
      </p>
      <p class="detail">{item.detail}</p>
    </div>
  {:else if item.kind === 'reply'}
    <p class="reply"><span class="dot"></span>{item.text}</p>
  {:else}
    <div class="delegates">
      {#each item.delegates as delegate (delegate.id)}
        <button type="button" onclick={() => { demo.panel.openDelegateId = delegate.id; }}>
          <Sprite {provider} task={delegate.finishedAt === null ? 'working' : 'idle'} size={24} place="notch" phase={delegate.id * 0.3} />
          <span class="about">
            <span class="title">{delegate.title}</span>
            <span class="doing">{delegate.finishedAt === null ? delegate.feed.at(-1)?.detail : 'general-purpose'}</span>
          </span>
          <span class="state {delegate.status}">{DELEGATE_STATUS[delegate.status]}</span>
          <span class="time">{duration(delegate)}</span>
          <Icon name="chevronRight" size={11} weight={2.5} />
        </button>
      {/each}
    </div>
  {/if}
{/each}

<style>
  p {
    margin: 0;
  }

  .tool,
  .reply {
    padding: 4px 0;
    animation: enter 0.2s ease-out;
  }

  .tool {
    display: grid;
    gap: 2px;
  }

  @keyframes enter {
    from { opacity: 0; translate: 0 4px; }
  }

  .name {
    display: flex;
    align-items: center;
    gap: 8px;
    color: var(--app-text);
    font: 600 13px/16px var(--font-system);
  }

  .dot {
    flex: none;
    width: 5px;
    height: 5px;
    border-radius: 50%;
    background: var(--app-blue);
  }

  .dot.running { background: var(--app-amber); }
  .dot.success { background: var(--app-green); }
  .dot.error { background: var(--app-red); }

  .status {
    font-weight: 400;
    font-size: 12px;
  }

  .status.success { color: var(--app-green); }
  .status.error { color: var(--app-red); }

  .detail {
    overflow: hidden;
    padding-left: 13px;
    color: var(--app-text-dim);
    font: italic 400 12px/15px var(--font-system);
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .reply {
    display: grid;
    grid-template-columns: auto 1fr;
    gap: 8px;
    color: #fff;
    font: 400 13px/17px var(--font-system);
  }

  .reply .dot {
    margin-top: 6px;
  }

  .delegates {
    margin: 4px 0;
    padding: 4px 0;
    border-radius: 8px;
    box-shadow: inset 0 0 0 1px rgb(255 255 255 / 0.12);
  }

  .delegates button {
    display: flex;
    align-items: center;
    gap: 8px;
    width: 100%;
    padding: 4px 10px;
    border: 0;
    background: none;
    color: var(--app-text-secondary);
    font: 400 11px/14px var(--font-system);
    text-align: left;
    cursor: pointer;
    animation: enter 0.2s ease-out;
  }

  .delegates button:hover .title {
    color: #fff;
  }

  .about {
    display: grid;
    flex: 1;
    gap: 1px;
    min-width: 0;
  }

  .title,
  .doing {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .title {
    color: var(--app-text);
    font-weight: 500;
    font-size: 12px;
  }

  .doing {
    color: var(--app-text-dim);
  }

  .state.success { color: var(--app-green); }
  .state.error { color: var(--app-red); }

  .time {
    margin-left: -3px;
    font-variant-numeric: tabular-nums;
  }
</style>
