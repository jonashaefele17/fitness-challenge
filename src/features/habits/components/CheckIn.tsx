import { useEffect, useState } from 'react';
import { cn, showToast } from '@/shared/lib';
import { Button, CheckIcon, ChevronLeftIcon, ChevronRightIcon, Sheet } from '@/shared/ui';
import { useHabitDays, useHabitWeeks, useMyHabits, useSetHabitEntry } from '../api/useHabits';
import { formatDay, todayKey } from '../dates';
import { ruleText, startValue, valueText } from '../habitText';
import type { Habit, HabitDay, HabitValue, HabitWeek } from '../types';
import { HabitInput } from './HabitInput';

interface Item {
  habit: Habit;
  day: HabitDay;
  week: HabitWeek | undefined;
}

/** A day's habits in check-in order: morning first, then the order of my list. */
function useDayItems(onDate: string): Item[] {
  const habits = (useMyHabits().data ?? []).filter((h) => !h.archived);
  const days = useHabitDays(onDate, onDate).data ?? [];
  const weeks = useHabitWeeks(onDate, onDate).data ?? [];
  return habits
    .flatMap((habit) => {
      const day = days.find((d) => d.habitId === habit.id);
      if (!day || day.paused || (!day.due && day.frequency !== 'weekly')) return [];
      // A past day is judged by the definition of that day; the input here is built from
      // today's. If the kind of input changed in between, that day cannot be entered.
      if (day.inputType !== habit.current.inputType) return [];
      return [{ habit, day, week: weeks.find((w) => w.habitId === habit.id) }];
    })
    .sort((a, b) => Number(a.day.timeOfDay === 'evening') - Number(b.day.timeOfDay === 'evening'));
}

/** Not answered yet that day (weekly: nothing today and the week's target not reached). */
function isOpen(item: Item): boolean {
  return item.day.frequency === 'weekly'
    ? item.day.value === null && item.week?.state !== 'done'
    : item.day.state === 'open';
}

/** Done that day (weekly: done that day or the week's target reached). */
function isDone(item: Item): boolean {
  return item.day.state === 'done' || item.week?.state === 'done';
}

/**
 * Heute: one tile per habit due today with its state; the check-in asks one question per
 * screen (under 20 seconds). Habits fed from trainings only show their state.
 */
export function CheckIn({
  openHabitId = null,
  onOpened,
}: {
  /** Open the check-in right at this habit (from a reminder). */
  openHabitId?: string | null;
  onOpened?: () => void;
} = {}) {
  const [today] = useState(todayKey);
  const items = useDayItems(today);
  const [start, setStart] = useState<number | null>(null);
  const askable = items.filter((i) => i.day.source !== 'training');
  // From a reminder: open at that habit once today's habits are known.
  const linked = openHabitId ? askable.findIndex((i) => i.habit.id === openHabitId) : -1;
  // Each link opens it once: closing must not reopen it while the link is still there.
  const [openedFor, setOpenedFor] = useState<string | null>(null);
  if (openHabitId === null && openedFor !== null) setOpenedFor(null);
  if (linked >= 0 && openHabitId !== openedFor) {
    setOpenedFor(openHabitId);
    setStart(linked);
  }
  // The parent clears the link by navigating, which is not allowed while rendering.
  useEffect(() => {
    if (openedFor !== null && openHabitId === openedFor) onOpened?.();
  }, [openedFor, openHabitId, onOpened]);
  if (items.length === 0) return null;
  const open = askable.filter(isOpen);

  // Counted: what the check-in asks (sport comes from trainings and has its tile only).
  const done = askable.filter(isDone).length;

  return (
    <section className="flex flex-col gap-3 rounded-card bg-surface-2 py-4">
      <div className="flex items-baseline justify-between px-4">
        <h2 className="text-body font-semibold">Check-in</h2>
        <span className="text-footnote text-text-muted">
          {done} von {askable.length}
        </span>
      </div>
      <ul className="no-scrollbar flex gap-2 overflow-x-auto px-4">
        {items.map((item) => (
          <li key={item.habit.id} className="shrink-0">
            <Tile
              item={item}
              onOpen={() => {
                if (item.day.source === 'training') {
                  showToast('Zählt deine Trainings – nichts einzutragen.');
                  return;
                }
                setStart(askable.indexOf(item));
              }}
            />
          </li>
        ))}
      </ul>
      {askable.length > 0 && (
        <div className="px-4">
          <Button
            className="w-full"
            variant={open.length > 0 ? 'tinted' : 'ghost'}
            onClick={() => {
              setStart(open[0] ? askable.indexOf(open[0]) : 0);
            }}
          >
            {open.length > 0 ? 'Check-in starten' : 'Erledigt ✓ · Ändern'}
          </Button>
        </div>
      )}
      <CheckInFlow
        items={askable}
        start={start}
        day={today}
        isToday
        onClose={() => {
          setStart(null);
        }}
      />
    </section>
  );
}

/** The index the check-in starts at: the first open question, else the first. */
function firstOpen(askable: Item[]): number {
  return Math.max(0, askable.findIndex(isOpen));
}

/**
 * A day's habits as one row ("3 von 5"); a tap opens the check-in for that day, so a
 * forgotten day can be entered afterwards (calendar day sheet, Ich → Habits). Nothing for
 * days still to come or days without habits to answer.
 */
export function DayHabits({ day, label = 'Habits' }: { day: string; label?: string }) {
  const [today] = useState(todayKey);
  const askable = useDayItems(day).filter((i) => i.day.source !== 'training');
  const [start, setStart] = useState<number | null>(null);
  if (day > today || askable.length === 0) return null;
  const done = askable.filter(isDone).length;
  return (
    <>
      <button
        type="button"
        onClick={() => {
          setStart(firstOpen(askable));
        }}
        className="flex min-h-tap w-full items-center gap-3 rounded-card bg-surface-2 px-4 py-2 text-left active:bg-surface-3"
      >
        <span className="flex-1 text-subhead text-text-muted">{label}</span>
        <span className="text-subhead font-semibold tabular-nums">
          {done} von {askable.length}
        </span>
        <ChevronRightIcon aria-hidden className="shrink-0 text-text-subtle" />
      </button>
      <CheckInFlow
        items={askable}
        start={start}
        day={day}
        isToday={day === today}
        onClose={() => {
          setStart(null);
        }}
      />
    </>
  );
}

/**
 * A quiet tile (as in the prototype): name small and grey, value bold. Done only tints the
 * border and text; partly met keeps a hint of it; missed turns the value grey.
 */
function Tile({ item, onOpen }: { item: Item; onOpen: () => void }) {
  const done = isDone(item);
  const partial = !done && item.day.state === 'partial';
  const missed = !done && item.day.state === 'missed';
  const weekly = item.day.frequency === 'weekly';
  const detail = weekly
    ? `${String(item.week?.doneDays ?? 0)}/${String(item.week?.target ?? item.habit.current.timesPerWeek ?? 0)} Woche`
    : (valueText(item.habit.current, item.day.value) ?? 'offen');
  return (
    <button
      type="button"
      onClick={onOpen}
      aria-label={`${item.habit.current.name}: ${detail}`}
      className={cn(
        'flex h-20 w-24 flex-col items-center justify-center gap-1 rounded-card border bg-surface-3 px-2 text-center active:bg-surface-2',
        done ? 'border-accent/30 text-accent' : 'border-border text-text-muted',
        partial && 'border-accent/20',
      )}
    >
      <span className="max-w-full truncate text-caption font-semibold">
        {item.habit.current.name}
      </span>
      <span
        className={cn(
          'max-w-full truncate text-footnote font-bold',
          done ? 'text-accent' : missed || detail === 'offen' ? 'text-text-subtle' : 'text-text',
        )}
      >
        {detail}
      </span>
    </button>
  );
}

/** One question per screen; one-tap answers move on by themselves. */
function CheckInFlow({
  items,
  start,
  day,
  isToday,
  onClose,
}: {
  items: Item[];
  start: number | null;
  /** The day the answers are saved for. */
  day: string;
  isToday: boolean;
  onClose: () => void;
}) {
  const [index, setIndex] = useState(0);
  const [draft, setDraft] = useState<HabitValue | null>(null);
  const [opened, setOpened] = useState<number | null>(null);
  const setEntry = useSetHabitEntry();
  // A fresh start each time it opens (state adjusted while rendering).
  if (start !== opened) {
    setOpened(start);
    if (start !== null) {
      setIndex(start);
      const item = items[start];
      setDraft(item ? (item.day.value ?? startValue(item.habit.current)) : null);
    }
  }
  const item = start === null ? undefined : items[index];
  const finished = start !== null && index >= items.length;

  function go(next: number) {
    setIndex(next);
    const nextItem = items[next];
    setDraft(nextItem ? (nextItem.day.value ?? startValue(nextItem.habit.current)) : null);
  }

  function save(value: HabitValue | null) {
    if (item && value) {
      setEntry.mutate({ habitId: item.habit.id, onDate: day, value });
    }
    go(index + 1);
  }

  return (
    <Sheet
      fullHeight
      open={start !== null}
      onOpenChange={(open) => {
        if (!open) onClose();
      }}
      title={isToday ? 'Check-in' : `Check-in · ${formatDay(day)}`}
      // One height for every question: the sheet does not jump between them.
      className="min-h-sheet-min"
    >
      {item && (
        <div className="flex min-h-sheet-min flex-col gap-6 pt-1">
          <div className="flex flex-col gap-1">
            <div className="flex min-h-tap items-center justify-between">
              {index > 0 ? (
                <button
                  type="button"
                  onClick={() => {
                    go(index - 1);
                  }}
                  className="-ml-2 flex min-h-tap items-center gap-1 rounded-pill px-2 text-subhead font-semibold text-accent active:bg-surface-2"
                >
                  <ChevronLeftIcon aria-hidden /> Zurück
                </button>
              ) : (
                <span />
              )}
              <span className="text-footnote text-text-muted">
                {index + 1} von {items.length}
              </span>
            </div>
            <h3 className="text-title-2 font-bold">{item.habit.current.name}</h3>
            <span className="text-subhead text-text-muted">
              {item.day.frequency === 'weekly'
                ? `${isToday ? 'Heute' : 'An dem Tag'} gemacht? · ${String(item.week?.doneDays ?? 0)}/${String(item.week?.target ?? 0)} ${isToday ? 'diese' : 'in der'} Woche`
                : ruleText(item.habit.current)}
            </span>
          </div>
          <HabitInput
            key={item.habit.id}
            def={item.habit.current}
            value={draft}
            onChange={setDraft}
            onAnswer={(value) => {
              setDraft(value);
              save(value);
            }}
          />
          <div className="mt-auto flex flex-col gap-2 pb-2">
            {item.habit.current.inputType !== 'yes_no' &&
              item.habit.current.inputType !== 'choice' && (
                <Button
                  size="lg"
                  missing={draft ? null : 'Trag erst einen Wert ein.'}
                  onClick={() => {
                    save(draft);
                  }}
                >
                  {index + 1 < items.length ? 'Weiter' : 'Fertig'}
                </Button>
              )}
            <Button
              variant="ghost"
              onClick={() => {
                go(index + 1);
              }}
            >
              Überspringen
            </Button>
          </div>
        </div>
      )}
      {finished && (
        <div className="flex flex-col items-center gap-4 py-6 text-center">
          <span className="flex size-16 items-center justify-center rounded-pill bg-accent text-title-1 text-on-accent">
            <CheckIcon className="size-8" />
          </span>
          <p className="text-title-3 font-semibold">Check-in erledigt</p>
          <Button size="lg" className="w-full" onClick={onClose}>
            Schließen
          </Button>
        </div>
      )}
    </Sheet>
  );
}
