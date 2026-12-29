<script lang="ts">
  import { useDemo, type AppWindow } from '../demo.svelte';
  import { accentStyle } from '../panel/accents';
  import { AGENTS, SUGGESTIONS } from '../scripts';
  import { countEntries, elapsedLabel, isBusy } from '../session';
  import { arrive, leave } from '../transitions';

  let { appWindow }: { appWindow: AppWindow } = $props();

  const demo = useDemo();

  const VISIBLE_SUGGESTIONS = 4;
  const TITLE_BAR_STAYS_VISIBLE = 80;
  const MENU_BAR = 38;

  const provider = $derived(appWindow.provider);
  const agent = $derived(AGENTS[provider]);
  const session = $derived(demo.find(provider));
  const isFront = $derived(demo.windows.every(({ order, isMinimized }) => isMinimized || order <= appWindow.order));
  const isWorking = $derived(session !== undefined && isBusy(session));

  const tried = $derived(session?.transcript.flatMap((item) => (item.kind === 'prompt' ? item.text : [])) ?? []);
  // Ones already tried go to the back, so the list keeps offering something new.
  const suggestions = $derived(
    SUGGESTIONS.toSorted((a, b) => tried.lastIndexOf(a) - tried.lastIndexOf(b)).slice(0, VISIBLE_SUGGESTIONS),
  );

  let element = $state<HTMLElement>();
  let output = $state<HTMLElement>();
  let input = $state<HTMLInputElement>();

  $effect(() => {
    void [countEntries(session?.transcript ?? []), session?.question, session?.task];
    output?.scrollTo({ top: output.scrollHeight });
  });

  // Not a form, because Enter before the page is ready would submit it natively and reload.
  function onkeydown(event: KeyboardEvent) {
    const question = session?.question;
    const option = Number(event.key) - 1;
    // Questions that take typed answers wait for Enter, because "2 retries" starts with a number too.
    if (question?.options[option] && !question.allowsTyping && !demo.drafts[provider]) {
      event.preventDefault();
      demo.answer(provider, { option });
    } else if (event.key === 'Enter' && !event.isComposing) {
      send();
    }
  }

  /** Answers the open question if it takes typed answers, and starts a new prompt otherwise. */
  function send() {
    const typed = demo.drafts[provider].trim();
    const question = session?.question;
    if (!typed || !question?.allowsTyping) {
      demo.submit(provider, typed);
      return;
    }
    const option = Number(typed) - 1;
    demo.drafts[provider] = '';
    demo.answer(provider, question.options[option] ? { option } : { typed });
  }

  function interruptOnEscape(event: KeyboardEvent) {
    if (event.key !== 'Escape' || !isWorking) return;
    event.stopPropagation();
    demo.interrupt(provider);
  }

  /** Escape goes to the front window when nothing else has a use for it: no focus, or a menu or notch that's already closed. */
  function onwindowkeydown(event: KeyboardEvent) {
    const isUnclaimed = event.target === document.body || (event.target as Element).matches('[aria-expanded="false"]');
    if (isUnclaimed && isFront && !demo.panel.isOpen) interruptOnEscape(event);
  }

  /** A click moves on to the prompt, like anywhere else in a terminal. A tap doesn't, or a phone's keyboard would pop up. */
  function press(event: MouseEvent, act: () => void) {
    event.stopPropagation();
    act();
    if ((event as PointerEvent).pointerType === 'mouse') input?.focus({ preventScroll: true });
  }

  function focusInput() {
    if (!getSelection()?.toString()) input?.focus({ preventScroll: true });
  }

  function drag(event: PointerEvent) {
    if (appWindow.isZoomed || !element || (event.target as HTMLElement).closest('button')) return;
    const handle = event.currentTarget as HTMLElement;
    const frame = element.getBoundingClientRect();
    const screen = element.offsetParent!.getBoundingClientRect();
    const start = { x: event.clientX - appWindow.offset.x, y: event.clientY - appWindow.offset.y };
    const home = { x: frame.left - appWindow.offset.x, y: frame.top - appWindow.offset.y };
    const clamp = (value: number, low: number, high: number) => Math.min(Math.max(value, low), high);

    handle.setPointerCapture(event.pointerId);
    const move = ({ clientX, clientY }: PointerEvent) => {
      appWindow.offset = {
        x: clamp(clientX - start.x, screen.left - home.x - frame.width + TITLE_BAR_STAYS_VISIBLE, screen.right - home.x - TITLE_BAR_STAYS_VISIBLE),
        y: clamp(clientY - start.y, screen.top - home.y + MENU_BAR, screen.bottom - home.y - TITLE_BAR_STAYS_VISIBLE),
      };
    };
    handle.addEventListener('pointermove', move);
    handle.addEventListener('lostpointercapture', () => handle.removeEventListener('pointermove', move), { once: true });
  }
</script>

<svelte:window onkeydown={onwindowkeydown} />

<!-- svelte-ignore a11y_no_noninteractive_element_interactions -- only adds Escape to the controls inside -->
<section
  bind:this={element}
  class={['window', provider, { zoomed: appWindow.isZoomed, front: isFront }]}
  style="{accentStyle(provider)};z-index:{appWindow.order}"
  style:translate={appWindow.isZoomed ? '0px 0px' : `${appWindow.offset.x}px ${appWindow.offset.y}px`}
  aria-label="{agent.name} terminal"
  onpointerdowncapture={() => { if (!isFront) demo.focusWindow(provider); }}
  onkeydown={interruptOnEscape}
  in:arrive={{ scale: 0.92, duration: 220 }}
  out:leave={{ scale: 0.94, y: 12, duration: 150 }}
>
  <!-- svelte-ignore a11y_no_static_element_interactions -- dragging is a mouse extra; everything here also has a button -->
  <header onpointerdown={drag} ondblclick={() => { appWindow.isZoomed = !appWindow.isZoomed; }}>
    <div class="lights">
      <button type="button" class="close" aria-label="Quit {agent.name}" onclick={() => demo.endSession(provider)}></button>
      <button type="button" class="minimize" aria-label="Minimize" onclick={() => { appWindow.isMinimized = true; }}></button>
      <button type="button" class="zoom" aria-label="Zoom" onclick={() => { appWindow.isZoomed = !appWindow.isZoomed; }}></button>
    </div>
    <h3>{agent.project} — {agent.command}</h3>
  </header>

  <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions -- a click anywhere focuses the input, which is reachable by Tab -->
  <div class="output" role="log" aria-live={demo.isPlayingIntro ? 'off' : 'polite'} bind:this={output} onclick={focusInput}>
    <p class="welcome"><span class="accent">✻ {agent.name}</span> ~/{agent.project} <span class="branch">{agent.branch}</span></p>

    {#each session?.transcript ?? [] as item (item.id)}
      {#if item.kind === 'prompt'}
        <p class="prompt">{item.text}</p>
      {:else if item.kind === 'reply'}
        <p class="entry"><span class="bullet"></span>{item.text}</p>
      {:else if item.kind === 'tool'}
        <div class="entry">
          <span class="bullet {item.status}"></span>
          <p><strong>{item.name}</strong>({item.detail})<br /><span class={['result', { failed: item.status === 'error' }]}>⎿ {item.status === 'running' ? 'Running…' : item.result}</span></p>
        </div>
      {:else}
        {#each item.delegates as delegate (delegate.id)}
          <div class="entry">
            <span class="bullet {delegate.status}"></span>
            <p><strong>Agent</strong>({delegate.title})<br /><span class="result">⎿ {delegate.finishedAt === null
              ? delegate.feed.at(-1)?.detail
              : delegate.status === 'error' ? 'Interrupted' : `Done in ${elapsedLabel(delegate.startedAt, delegate.finishedAt)}`}</span></p>
          </div>
        {/each}
      {/if}
    {/each}

    {#if session?.question}
      <div class="question">
        <p>{session.question.text}</p>
        {#each session.question.options as { label }, index (label)}
          <button type="button" onclick={(event) => press(event, () => demo.answer(provider, { option: index }))}>{index + 1}. {label}</button>
        {/each}
        {#if provider === 'claude'}<p class="hint">or answer from the notch ↑</p>{/if}
      </div>
    {:else if session && isWorking}
      <p class="working">{session.task === 'compacting' ? 'Compacting' : session.verb}… <span>({elapsedLabel(session.promptedAt, demo.now) ?? '0s'} · esc to interrupt)</span></p>
    {/if}

    <label>
      <span class="caret" aria-hidden="true">&gt;</span>
      <input
        bind:this={input}
        bind:value={demo.drafts[provider]}
        {onkeydown}
        placeholder={session?.question?.allowsTyping ? 'Type an answer, or pick a number.' : 'Type something nice. Or mean.'}
        aria-label="Message {agent.name}"
        autocomplete="off"
        autocapitalize="off"
        spellcheck="false"
        enterkeyhint="send"
        maxlength="200"
      />
    </label>
    <p class="suggestions">
      try
      {#each suggestions as text (text)}
        <button type="button" onclick={(event) => press(event, () => demo.submit(provider, text))}>{text}</button>
      {/each}
    </p>
  </div>
</section>

<style>
  .window {
    --left: 4.5%;
    --bottom: 100px;
    --width: min(590px, 100% - 24px);
    position: absolute;
    bottom: var(--bottom);
    /* Pulled in on smaller screens, so a window never opens partly out of sight. */
    left: min(var(--left), 100% - var(--width) - 12px);
    display: flex;
    flex-direction: column;
    width: var(--width);
    height: min(388px, 100% - 180px);
    border-radius: 12px;
    background: #16181d;
    box-shadow: 0 0 0 0.5px rgb(0 0 0 / 0.5), inset 0 0 0 0.5px rgb(255 255 255 / 0.18), 0 8px 24px rgb(0 0 0 / 0.22);
    color: #d5d8de;
    font: 400 12.5px/19px var(--font-mono);
    transition: box-shadow 0.2s;
    --focus-color: #fff;
  }

  .codex { --left: 47%; --bottom: 84px; }
  .devin { --left: 27%; --bottom: 116px; }

  .front {
    box-shadow: 0 0 0 0.5px rgb(0 0 0 / 0.6), inset 0 0 0 0.5px rgb(255 255 255 / 0.22), 0 18px 48px rgb(0 0 0 / 0.36);
  }

  .zoomed {
    inset: 46px 12px 92px;
    width: auto;
    height: auto;
  }

  header {
    position: relative;
    display: flex;
    flex: none;
    align-items: center;
    height: 34px;
    padding: 0 12px;
    border-radius: 12px 12px 0 0;
    background: #23262d;
    box-shadow: inset 0 0.5px 0 rgb(255 255 255 / 0.14);
    touch-action: none;
    user-select: none;
  }

  h3 {
    position: absolute;
    inset: 0;
    margin: 0;
    color: #8d929c;
    font: 600 12px/34px var(--font-system);
    text-align: center;
    pointer-events: none;
  }

  .front h3 {
    color: #c6cad2;
  }

  .lights {
    z-index: 1;
    display: flex;
    gap: 8px;
  }

  .lights button {
    position: relative;
    width: 12px;
    height: 12px;
    padding: 0;
    border: 0;
    border-radius: 50%;
    background: #4b4f58;
    cursor: pointer;
  }

  /* A bigger target than the 12px light. */
  .lights button::after {
    content: '';
    position: absolute;
    inset: -8px -4px;
  }

  .front .close, .lights:hover .close { background: #ff5f57; }
  .front .minimize, .lights:hover .minimize { background: #febc2e; }
  .front .zoom, .lights:hover .zoom { background: #28c840; }

  .output {
    flex: 1;
    overflow-y: auto;
    padding: 12px 16px 14px;
    scrollbar-width: none;
    cursor: text;
    user-select: text;
  }

  p {
    margin: 0;
    overflow-wrap: anywhere;
  }

  .welcome {
    margin-bottom: 12px;
    color: #7e838e;
  }

  .accent {
    margin-right: 6px;
    color: var(--accent);
    font-weight: 600;
  }

  .branch {
    margin-left: 4px;
    color: rgb(137 220 235 / 0.75);
  }

  .prompt {
    margin: 10px -8px;
    padding: 3px 8px;
    border-radius: 5px;
    background: rgb(255 255 255 / 0.07);
    color: #fff;
  }

  .prompt::before {
    content: '> ';
    color: #7e838e;
  }

  .entry {
    display: grid;
    grid-template-columns: 14px 1fr;
    margin-bottom: 6px;
    animation: enter 0.15s ease-out;
  }

  @keyframes enter {
    from { opacity: 0; }
  }

  .bullet {
    width: 7px;
    height: 7px;
    margin-top: 6px;
    border-radius: 50%;
    background: #e8eaee;
  }

  .bullet.running { background: #ffb300; animation: blink 0.8s ease-in-out infinite; }
  .bullet.success { background: #66bf73; }
  .bullet.error { background: #ff4d4d; }

  @keyframes blink {
    50% { opacity: 0.3; }
  }

  strong {
    color: #fff;
    font-weight: 600;
  }

  .result {
    color: #7e838e;
  }

  .result.failed {
    color: #ff8a80;
  }

  .question {
    display: grid;
    justify-items: start;
    gap: 2px;
    margin: 8px 0;
    padding: 8px 10px;
    border-left: 2px solid var(--accent);
    background: rgb(255 255 255 / 0.03);
    animation: enter 0.15s ease-out;
  }

  .question button {
    padding: 0;
    border: 0;
    background: none;
    color: #d5d8de;
    font: inherit;
    text-align: left;
    cursor: pointer;
  }

  .question button:hover,
  .question button:focus-visible {
    border-radius: 3px;
    color: var(--accent);
    text-decoration: underline;
    text-underline-offset: 3px;
  }

  .hint {
    color: #7e838e;
  }

  .working {
    margin: 8px 0;
    color: var(--accent);
  }

  .working::before {
    content: '✻ ';
    animation: spin 0.9s steps(1) infinite;
  }

  @keyframes spin {
    0% { content: '· '; }
    16.6% { content: '✢ '; }
    33.3% { content: '✳ '; }
    50% { content: '∗ '; }
    66.6% { content: '✻ '; }
    83.3% { content: '✽ '; }
  }

  .working span {
    color: #7e838e;
  }

  label {
    display: flex;
    gap: 8px;
    margin: 12px -8px 8px;
    padding: 7px 10px;
    border-radius: 7px;
    box-shadow: inset 0 0 0 1px rgb(255 255 255 / 0.2);
    transition: box-shadow 0.15s;
  }

  label:focus-within {
    box-shadow: inset 0 0 0 1px var(--accent);
  }

  .caret {
    color: var(--accent);
    font-weight: 700;
  }

  input {
    flex: 1;
    min-width: 0;
    padding: 0;
    border: 0;
    outline: 0;
    background: none;
    color: #fff;
    caret-color: var(--accent);
    font: inherit;
  }

  input::placeholder {
    color: #7e838e;
  }

  .suggestions {
    display: flex;
    flex-wrap: wrap;
    gap: 4px 12px;
    color: #7e838e;
    font-size: 11.5px;
    line-height: 18px;
  }

  .suggestions button {
    padding: 0;
    border: 0;
    background: none;
    color: #aeb3bd;
    font: inherit;
    text-align: left;
    text-decoration: underline;
    text-decoration-color: rgb(255 255 255 / 0.2);
    text-underline-offset: 3px;
    cursor: pointer;
  }

  .suggestions button:hover,
  .suggestions button:focus-visible {
    border-radius: 3px;
    color: #fff;
    text-decoration-color: var(--accent);
  }

  /* On a phone the windows sit under the open panel instead of beside it, so both stay readable. */
  @container screen (width < 700px) {
    .window {
      inset: 452px 8px 88px;
      width: auto;
      height: auto;
    }

    .zoomed { inset: 46px 8px 88px; }
    input { font-size: 16px; }
  }

  @media (prefers-reduced-motion: reduce) {
    .bullet.running, .working::before { animation: none; }
  }
</style>
