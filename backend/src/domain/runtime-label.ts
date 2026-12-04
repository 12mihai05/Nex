export function runtimeLabel(minutes: number | null | undefined): string | null {
  if (minutes == null || !Number.isInteger(minutes) || minutes <= 0) return null;
  const hours = Math.floor(minutes / 60);
  const remainder = minutes % 60;
  return [hours ? `${hours} h` : '', remainder ? `${remainder} m` : '']
    .filter(Boolean).join(' ');
}

export function broadcastDurationLabel(start: Date, end: Date): string | null {
  return runtimeLabel(Math.trunc((end.getTime() - start.getTime()) / 60_000));
}

export const runtimeDisplayInstruction =
  'When stating a verified movie, episode or broadcast duration, use hours and minutes such as 2 h 20 m, 2 h or 45 m. Use supplied duration labels where available. Omit unknown durations. Keep runtime filter bounds and reminder offsets in their original units.';
