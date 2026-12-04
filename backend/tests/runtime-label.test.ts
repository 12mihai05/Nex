import {describe, expect, it} from 'vitest';
import {broadcastDurationLabel, runtimeLabel} from '../src/domain/runtime-label.js';

describe('content duration labels', () => {
  it.each([
    [null, null], [0, null], [-1, null], [59.5, null], [1, '1 m'],
    [59, '59 m'], [60, '1 h'], [61, '1 h 1 m'], [120, '2 h'],
    [140, '2 h 20 m'], [1441, '24 h 1 m'],
  ] as const)('formats %s as %s', (minutes, label) => {
    expect(runtimeLabel(minutes)).toBe(label);
  });

  it('uses elapsed time across a clock change and omits invalid spans', () => {
    const start = new Date('2026-10-25T02:10:00+02:00');
    const end = new Date('2026-10-25T03:30:00+01:00');
    expect(broadcastDurationLabel(start, end)).toBe('2 h 20 m');
    expect(broadcastDurationLabel(end, start)).toBeNull();
  });
});
