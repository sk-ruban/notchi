import assert from 'node:assert/strict';
import { test } from 'node:test';
import { elapsedLabel, tokensLabel } from '../src/demo/session.ts';
import { cssSpring } from '../src/lib/spring.ts';

const STARTED_AT = 1_000_000;

const ELAPSED_BY_MS = { 900: null, 3_200: '3s', 59_999: '59s', 72_000: '1m 12s' };
for (const [ms, label] of Object.entries(ELAPSED_BY_MS)) {
  test(`${ms}ms reads as ${label ?? 'nothing'}`, () => assert.equal(elapsedLabel(STARTED_AT, STARTED_AT + Number(ms)), label));
}

const LABEL_BY_TOKENS = { 950: '950', 61_000: '61K', 854_000_000: '854M', 1_106_000_000: '1.1B' };
for (const [tokens, label] of Object.entries(LABEL_BY_TOKENS)) {
  test(`${tokens} tokens read as ${label}`, () => assert.equal(tokensLabel(Number(tokens)), label));
}

// SwiftUI's .spring(response: 0.5, dampingFraction: 0.78), worked out by hand from the damped oscillator:
// it settles to within 0.1% after ln(1000) / (0.78 * 4π) seconds and peaks at 1 + e^(-0.78π / √(1 - 0.78²)).
const OPEN_SPRING_MS = '705ms';
const OPEN_SPRING_PEAK = '1.020';

test('the opening spring settles in 705ms', () => assert.equal(cssSpring(0.5, 0.78).split(' ')[0], OPEN_SPRING_MS));

test('the opening spring overshoots by 2%', () => {
  const stops = cssSpring(0.5, 0.78).match(/linear\((.*)\)/)![1].split(',').map(Number);
  assert.equal(Math.max(...stops).toFixed(3), OPEN_SPRING_PEAK);
});
