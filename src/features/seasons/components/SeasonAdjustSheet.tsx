import { useState } from 'react';
import { useUserId } from '@/features/auth';
import {
  formatGoalTarget,
  goalTitle,
  goalTodayKey,
  GoalAdjustEditor,
  useGoals,
  type Goal,
} from '@/features/goals';
import { ChevronRightIcon, Sheet } from '@/shared/ui';
import { useSeasonGoalFrame, useSeasonGoalLinks, useSeasonHabits } from '../api/useSeasons';
import { seasonHabitRuleText, seasonWindowText } from '../format';
import { myGoalIds } from '../setup';
import type { Season } from '../types';

/**
 * My adjustment window at the start of a stage, in one place: my season goals (each opens
 * the goal editor for target and minimum only) and my season habits (each opens the habit,
 * plugged in by the caller). Changes apply from the stage's start, at once with
 * "Rückgängig".
 */
export function SeasonAdjustSheet({
  season,
  open,
  onOpenChange,
  onOpenHabit,
}: {
  season: Season;
  open: boolean;
  onOpenChange: (open: boolean) => void;
  /** Opens one of my habits (the caller closes this sheet first). */
  onOpenHabit: (habitId: string) => void;
}) {
  const userId = useUserId();
  const [today] = useState(goalTodayKey);
  // Lives outside the content so "Rückgängig" works after closing.
  const goalFrame = useSeasonGoalFrame(season);
  const goals = useGoals().data ?? [];
  const links = useSeasonGoalLinks(open ? season.id : null).data ?? [];
  const habits = (useSeasonHabits(open ? season.id : null).data ?? []).filter(
    (h) => h.userId === userId,
  );
  const mine = myGoalIds(links, userId);
  const myGoals = goals.filter((g) => mine.has(g.id) && g.archivedAt === null);
  const [editing, setEditing] = useState<Goal | null>(null);
  const [editOpen, setEditOpen] = useState(false);
  const until = season.me?.windowOpenUntil ?? null;
  const frame = goalFrame?.adjust ?? null;

  return (
    <Sheet open={open} onOpenChange={onOpenChange} title="Ziele anpassen">
      <div className="flex flex-col gap-5 pt-1">
        <p className="text-footnote text-text-muted">
          {frame?.hint ?? 'Das Anpassungsfenster ist zu.'}
          {until && ` Das Fenster ist ${seasonWindowText(until, today)} offen.`}
        </p>
        {myGoals.length > 0 && (
          <section className="flex flex-col gap-2">
            <h3 className="px-1 text-footnote font-semibold text-text-muted">Saisonziele</h3>
            <ul className="flex flex-col divide-y divide-border rounded-card bg-surface-2">
              {myGoals.map((goal) => (
                <li key={goal.id}>
                  <Row
                    label={goalTitle(goal)}
                    detail={[
                      `Ziel ${formatGoalTarget(goal.targetValue, goal)}`,
                      goal.minValue !== null &&
                        `Mindestziel ${formatGoalTarget(goal.minValue, goal)}`,
                    ]
                      .filter(Boolean)
                      .join(' · ')}
                    disabled={!frame}
                    onClick={() => {
                      setEditing(goal);
                      setEditOpen(true);
                    }}
                  />
                </li>
              ))}
            </ul>
          </section>
        )}
        {habits.length > 0 && (
          <section className="flex flex-col gap-2">
            <h3 className="px-1 text-footnote font-semibold text-text-muted">Saison-Habits</h3>
            <ul className="flex flex-col divide-y divide-border rounded-card bg-surface-2">
              {habits.map((habit) => (
                <li key={habit.habitId}>
                  <Row
                    label={habit.definition.name}
                    detail={seasonHabitRuleText(habit)}
                    disabled={!frame}
                    onClick={() => {
                      onOpenHabit(habit.habitId);
                    }}
                  />
                </li>
              ))}
            </ul>
          </section>
        )}
        <p className="px-1 text-footnote text-text-subtle">
          Startwert und Zeitraum bleiben fest. Im Feed steht, dass du angepasst hast – Werte nur,
          soweit du sie teilst.
        </p>
      </div>
      {editing && frame && (
        <GoalAdjustEditor
          goal={editing}
          adjust={frame}
          stageTargets={goalFrame?.stageTargets ?? null}
          open={open && editOpen}
          onOpenChange={setEditOpen}
        />
      )}
    </Sheet>
  );
}

function Row({
  label,
  detail,
  disabled,
  onClick,
}: {
  label: string;
  detail: string;
  disabled: boolean;
  onClick: () => void;
}) {
  return (
    <button
      type="button"
      disabled={disabled}
      onClick={onClick}
      className="flex min-h-tap w-full items-center gap-3 px-4 py-2 text-left active:bg-surface-3 disabled:opacity-50"
    >
      <span className="flex min-w-0 flex-1 flex-col">
        <span className="truncate text-body">{label}</span>
        <span className="truncate text-footnote text-text-muted tabular-nums">{detail}</span>
      </span>
      <ChevronRightIcon aria-hidden className="shrink-0 text-text-subtle" />
    </button>
  );
}
