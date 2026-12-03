import { useEffect, useState } from 'react';

/** Local day as "2026-11-24". */
function localDayKey(date: Date): string {
  return `${String(date.getFullYear())}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`;
}

/** How often an open app looks whether the day has changed (ms). */
const CHECK_MS = 60_000;

/**
 * Today's local day, kept up to date: an app left open over midnight – or brought back the
 * next morning without a reload, as iOS does with home-screen apps – notices the new day.
 */
export function useTodayKey(): string {
  const [today, setToday] = useState(() => localDayKey(new Date()));
  useEffect(() => {
    const check = () => {
      setToday(localDayKey(new Date()));
    };
    const timer = setInterval(check, CHECK_MS);
    document.addEventListener('visibilitychange', check);
    window.addEventListener('pageshow', check);
    window.addEventListener('focus', check);
    return () => {
      clearInterval(timer);
      document.removeEventListener('visibilitychange', check);
      window.removeEventListener('pageshow', check);
      window.removeEventListener('focus', check);
    };
  }, []);
  return today;
}
