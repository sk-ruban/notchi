<script lang="ts">
  import { accentStyle } from '../demo/panel/accents';
  import { seriesFor, totalsFor } from '../demo/panel/costs';
  import CostChart from '../demo/panel/CostChart.svelte';
  import { dollars } from '../demo/panel/format';
  import QuestionCard from '../demo/panel/QuestionCard.svelte';
  import UsageRing from '../demo/panel/UsageRing.svelte';
  import { tokensLabel } from '../demo/session';
  import Sprite from '../demo/Sprite.svelte';
  import { prefersReducedMotion } from '../lib/motion';
  import Squircle from './Squircle.svelte';

  const PERMISSION = {
    header: 'Permission Request',
    text: 'git push origin main',
    options: [{ label: 'Yes' }, { label: 'Yes, and don’t ask again' }, { label: 'No' }],
  };
  const THANKS = ['Pushed. That went out before you even switched windows.', 'Pushed. It won’t ask about this one again.', 'Okay, it stays on your machine.'];
  const ASKS_AGAIN_AFTER_MS = 3_600;

  let answered = $state<number | null>(null);
  let permission: HTMLElement;

  function answer(choice: { option: number } | { typed: string }) {
    if (!('option' in choice)) return;
    // The pressed button is about to go, so focus waits on the group around it.
    if (permission.contains(document.activeElement)) permission.focus({ preventScroll: true });
    answered = choice.option;
    setTimeout(() => { answered = null; }, ASKS_AGAIN_AFTER_MS);
  }

  const USED_AT_FIRST = 46;
  const USED_AT_WARNING = 82;
  const FILLS_EVERY_MS = 45;

  let used = $state(USED_AT_WARNING);

  function fillLimit() {
    if (prefersReducedMotion()) return;
    used = USED_AT_FIRST;
    const timer = setInterval(() => {
      used++;
      if (used >= USED_AT_WARNING) clearInterval(timer);
    }, FILLS_EVERY_MS);
  }

  const CHART_HEIGHT = 176;

  const series = seriesFor('all');
  let day = $state<number | null>(null);
  const totals = $derived(totalsFor('all', day));
</script>

<section class="column">
  <h2>It hangs around for the boring parts too.</h2>
  <div class="features">
    <article>
      <Squircle>
        <div class="permission" bind:this={permission} role="group" aria-label={PERMISSION.header} aria-live="polite" tabindex="-1" style={accentStyle('claude')}>
          <div class="island">
            <Sprite provider="claude" task={answered === null ? 'waiting' : 'idle'} mood={answered === null ? 'neutral' : 'happy'} size={64} />
          </div>
          {#if answered === null}
            <QuestionCard question={PERMISSION} isReadOnly={false} onanswer={answer} usesNumberKeys={false} />
          {:else}
            <p class="thanks">{THANKS[answered]}</p>
          {/if}
        </div>
      </Squircle>
      <h3>Answer from the notch</h3>
      <p>Claude’s questions and permission requests show up here. Click one, and it carries on without you leaving what you were doing.</p>
    </article>

    <article>
      <Squircle onarrive={fillLimit}>
        <div class="limit">
          <div class="gauge">
            <UsageRing percent={used} />
            <Sprite provider="claude" task={used >= USED_AT_WARNING ? 'waiting' : 'working'} mood={used >= USED_AT_WARNING ? 'sad' : 'neutral'} size={64} place="notch" />
          </div>
          <p><strong>{100 - used}% of your session left</strong>Resets in 48m</p>
        </div>
      </Squircle>
      <h3>See the limit coming</h3>
      <p>A ring beside the notch fills as you use up your plan. With 20% to go it speaks up, and tells you when the limit resets.</p>
    </article>

    <article>
      <Squircle>
        <div class="costs">
          <dl>
            <div><dt>{day === null ? 'Today' : 'That day'}</dt><dd>{dollars(totals.dayDollars)}</dd></div>
            <div><dt>30d</dt><dd>{dollars(totals.windowDollars)}</dd></div>
            <div><dt>30d toks</dt><dd>{tokensLabel(totals.windowTokens)}</dd></div>
          </dl>
          <CostChart {series} height={CHART_HEIGHT} bind:selectedDay={day} />
        </div>
      </Squircle>
      <h3>Know what it costs</h3>
      <p>Spend for all three agents over 30 days, 90 days or a year, with token counts for sessions on your Mac. Notchi keeps the history even after your agents delete their logs.</p>
    </article>
  </div>
</section>

<style>
  section {
    padding-top: 176px;
  }

  h3 {
    margin: 26px 0 6px;
  }

  article p {
    max-width: 24em;
  }

  article > p {
    color: var(--ink-soft);
  }

  /* The shapes are all as tall as the tallest, and the words below them line up. */
  .features {
    display: grid;
    grid-template-columns: repeat(3, minmax(0, 1fr));
    grid-template-rows: auto auto auto;
    column-gap: 28px;
    margin-top: 48px;
  }

  article {
    display: grid;
    grid-row: span 3;
    grid-template-rows: subgrid;
  }

  .permission {
    padding: 8px 16px 16px;
    border-radius: 24px;
    /* The ring goes inside, because the shape around it cuts off anything outside. */
    --focus-gap: -8px;
  }

  .island {
    display: grid;
    place-items: end center;
    height: 72px;
    padding-bottom: 2px;
  }

  .thanks {
    display: grid;
    place-items: center;
    height: 156px;
    margin: 0;
    padding: 0 24px;
    font: 500 14px/20px var(--font-system);
    text-align: center;
  }

  .limit {
    display: grid;
    justify-items: center;
    gap: 14px;
    padding: 20px;
  }

  .gauge {
    display: grid;
    place-items: center;
  }

  .gauge > :global(*) {
    grid-area: 1 / 1;
  }

  .gauge :global(.ring) {
    width: 160px;
    height: 160px;
  }

  /* Finer than beside the notch, where it has to be read at a tenth of the size. */
  .gauge :global(.ring g) {
    stroke-width: 2;
  }

  .limit p {
    color: var(--app-text-secondary);
    font: 400 13px/18px var(--font-system);
    text-align: center;
  }

  .limit strong {
    display: block;
    color: var(--app-text);
    font: 600 17px/22px var(--font-system);
    font-variant-numeric: tabular-nums;
  }

  .costs {
    padding: 20px 22px 22px;
  }

  dl {
    display: flex;
    justify-content: space-between;
    margin: 0 0 14px;
  }

  dt,
  dd {
    margin: 0;
    font: 400 11px/14px var(--font-system);
  }

  dt {
    color: var(--app-text-secondary);
  }

  dd {
    font-weight: 600;
    font-size: 16px;
    line-height: 21px;
    font-variant-numeric: tabular-nums;
  }

  @media (width < 1000px) {
    .features {
      grid-template-columns: minmax(0, 440px);
      grid-template-rows: none;
      justify-content: center;
      row-gap: 56px;
    }

    article {
      display: block;
      grid-row: auto;
    }
  }

  @media (width < 700px) {
    section { padding-top: 112px; }
    .features { margin-top: 36px; }
  }
</style>
