const HALF_USED = 50;
const NEARLY_USED = 80;

export function usageColor(percent: number): string {
  if (percent < HALF_USED) return 'var(--app-green)';
  return percent < NEARLY_USED ? 'var(--app-amber)' : 'var(--app-red)';
}
