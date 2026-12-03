import { act, renderHook } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { useTodayKey } from './useTodayKey';

afterEach(() => {
  vi.useRealTimers();
});

describe('useTodayKey', () => {
  it('notices the new day when the app comes back', () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date(2026, 11, 3, 23, 50));
    const { result } = renderHook(() => useTodayKey());
    expect(result.current).toBe('2026-12-03');

    vi.setSystemTime(new Date(2026, 11, 4, 7, 0));
    act(() => {
      document.dispatchEvent(new Event('visibilitychange'));
    });
    expect(result.current).toBe('2026-12-04');
  });

  it('notices midnight while the app stays open', () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date(2026, 11, 3, 23, 59, 30));
    const { result } = renderHook(() => useTodayKey());
    act(() => {
      vi.advanceTimersByTime(60_000);
    });
    expect(result.current).toBe('2026-12-04');
  });
});
