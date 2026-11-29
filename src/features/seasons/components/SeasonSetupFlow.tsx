import { useState, type ReactNode } from 'react';
import { useUserId } from '@/features/auth';
import {
  WeighReminderFields,
  WeightShareChoice,
  useBodySettings,
  useSaveBodySettings,
} from '@/features/body';
import {
  FlowStepHeader,
  formatGoalPeriod,
  goalTitle,
  goalTodayKey,
  GoalCreateFlow,
  GoalDetailSheet,
  GoalValues as GoalValuesLine,
  useCreateGoal,
  useGoalMetrics,
  useGoals,
  useGoalStartSuggestion,
  useUpdateGoal,
  validateGoalValues,
  formatGoalValue,
  noReference,
  type Goal,
  type GoalMetric,
  type GoalReference,
} from '@/features/goals';
import { useActiveGroup, useGroupMembers } from '@/features/groups';
import { HabitSheet, useMyHabits, type Habit, type HabitDefinition } from '@/features/habits';
import { Avatar } from '@/features/profile';
import { cn, showToast } from '@/shared/lib';
import { Button, CheckIcon, ChevronRightIcon, FieldGroup, PlusIcon, Sheet } from '@/shared/ui';
import {
  useLinkSeasonGoal,
  useLinkSeasonHabit,
  useRefreshSeasons,
  useSeasonGoalFrame,
  useSeasonGoalLinks,
  useSeasonHabits,
  useSeasonParticipants,
  useSetSeasonReady,
  useUnlinkSeasonGoal,
  useUnlinkSeasonHabit,
} from '../api/useSeasons';
import {
  missingMetricsText,
  seasonCountdownText,
  seasonErrorText,
  seasonHabitEditText,
  seasonHabitQuotaText,
  seasonHabitRuleText,
  seasonRulesLines,
  seasonWeekText,
  shortDayText,
} from '../format';
import { canEditMySeasonGoals, canMarkReady, readyLocks, startWindowUntil } from '../season';
import {
  linkableGoals,
  myGoalIds,
  seasonStarted,
  readSetupStep as readStep,
  setupDaysLeftText,
  setupSteps,
  writeSetupStep as writeStep,
  type SetupStep,
} from '../setup';
import type { Season } from '../types';
import { GoalValuesEditor, type GoalValues } from './GoalValuesEditor';

const TRAININGS = 'trainings_per_week';
const DEFAULT_CHECKIN_TIME = '08:00';

/**
 * The season setup, one thing per screen: frame (read only) → training goal (required) →
 * further goals → habits → sharing the weight → rhythms (when the rules ask) → summary with
 * "Bereit". Everything is saved as it is chosen, so the flow can be closed and resumed at the
 * screen it was left on; everything stays changeable until the start (catching up after the
 * start, and as a late entrant: until "Bereit").
 */
export function SeasonSetupFlow({
  season,
  open,
  onOpenChange,
}: {
  season: Season;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const steps = setupSteps(season.rules);
  const [step, setStepState] = useState<SetupStep>('frame');
  const setStep = (next: SetupStep) => {
    setStepState(next);
    writeStep(season.id, next);
  };
  // Resume where I left off each time it opens (state adjusted while rendering).
  const [wasOpen, setWasOpen] = useState(false);
  if (open !== wasOpen) {
    setWasOpen(open);
    if (open) {
      const remembered = readStep(season.id);
      setStepState(remembered && steps.includes(remembered) ? remembered : 'frame');
    }
  }
  const index = Math.max(0, steps.indexOf(step));
  const counted = steps.filter((s) => s !== 'summary');
  const header = (
    <FlowStepHeader
      onBack={
        index > 0
          ? () => {
              setStep(steps[index - 1] ?? 'frame');
            }
          : undefined
      }
      counter={
        step === 'summary'
          ? null
          : `${String(counted.indexOf(step) + 1)} von ${String(counted.length)}`
      }
    />
  );
  const next = () => {
    setStep(steps[index + 1] ?? 'summary');
  };
  const editable = canEditMySeasonGoals(season);

  let content: ReactNode;
  if (step === 'frame') content = <FrameStep season={season} header={header} onNext={next} />;
  else if (step === 'training')
    content = <TrainingStep season={season} header={header} onNext={next} editable={editable} />;
  else if (step === 'extra')
    content = <ExtraStep season={season} header={header} onNext={next} editable={editable} />;
  else if (step === 'habits')
    content = <HabitsStep season={season} header={header} onNext={next} editable={editable} />;
  else if (step === 'share') content = <ShareStep header={header} onNext={next} />;
  else if (step === 'rhythms')
    content = <RhythmsStep season={season} header={header} onNext={next} />;
  else
    content = (
      <SummaryStep
        season={season}
        header={header}
        onEdit={setStep}
        onDone={() => {
          onOpenChange(false);
        }}
      />
    );

  return (
    <Sheet
      fullHeight
      open={open}
      onOpenChange={onOpenChange}
      title="Saison einrichten"
      className="min-h-sheet-min"
    >
      {content}
    </Sheet>
  );
}

// ---------------------------------------------------------------------------
// Shared bits
// ---------------------------------------------------------------------------

function Screen({
  header,
  title,
  hint,
  children,
  footer,
}: {
  header: ReactNode;
  title: string;
  hint?: string | undefined;
  children?: ReactNode;
  footer?: ReactNode;
}) {
  return (
    <div className="flex min-h-sheet-min flex-col gap-5 pt-1">
      <div className="flex flex-col gap-1">
        {header}
        <h3 className="text-title-2 font-bold">{title}</h3>
        {hint && <p className="text-subhead text-text-muted">{hint}</p>}
      </div>
      {children}
      {footer && <div className="mt-auto flex flex-col gap-2 pb-2">{footer}</div>}
    </div>
  );
}

function NextButton({ onNext, label = 'Weiter' }: { onNext: () => void; label?: string }) {
  return (
    <Button size="lg" onClick={onNext}>
      {label}
    </Button>
  );
}

/**
 * My goals in the season, the metric catalogue and the writes that keep them linked. The
 * writes use promises, not mutate callbacks: a screen is often gone (next step) before the
 * database answers, and linking after creating must still happen.
 */
function useMySeasonGoals(season: Season) {
  const userId = useUserId();
  const links = useSeasonGoalLinks(season.id).data ?? [];
  const goals = useGoals().data ?? [];
  const metrics = useGoalMetrics().data ?? [];
  const ids = myGoalIds(links, userId);
  const linked = goals.filter((g) => ids.has(g.id));
  const create = useCreateGoal();
  const update = useUpdateGoal();
  const link = useLinkSeasonGoal();
  const unlink = useUnlinkSeasonGoal();
  const startsOn = season.me?.startsOn ?? season.startsOn;

  const refused = (fallback: string) => (error: unknown) => {
    showToast(seasonErrorText(error) ?? fallback);
  };
  /** Resolves to whether it worked. */
  const linkGoal = (goal: Pick<Goal, 'id' | 'metric'>) =>
    link.mutateAsync({ seasonId: season.id, goal }).then(
      () => true,
      (error: unknown) => {
        refused('Ziel konnte nicht in die Saison übernommen werden.')(error);
        return false;
      },
    );

  /**
   * New target and minimum of a season goal (before the start: for its whole period). The
   * period and visibility are the season's.
   */
  function updateValues(goal: Goal, values: GoalValues) {
    if (values.target === null) return;
    if (values.target === goal.targetValue && values.min === goal.minValue) return;
    update
      .mutateAsync({
        goalId: goal.id,
        startsOn,
        endsOn: season.endsOn,
        startValue: goal.startValue,
        minValue: values.min,
        targetValue: values.target,
        visibility: 'shared',
        // Not locked yet: the values hold for the whole season (one version from my start).
        validFrom: startsOn,
      })
      .catch(refused('Änderung konnte nicht gespeichert werden.'));
  }

  return {
    goals,
    linked,
    ids,
    metrics,
    startsOn,
    /** A new goal for the season (shared, season period), linked once it is saved. */
    createLinked(
      metric: GoalMetric,
      reference: GoalReference,
      values: GoalValues,
      label: string | null,
    ) {
      if (values.target === null) return;
      const id = crypto.randomUUID();
      create
        .mutateAsync({
          input: {
            id,
            metric: metric.key,
            reference,
            reps: null,
            startsOn,
            endsOn: season.endsOn,
            startValue: values.start,
            minValue: values.min,
            targetValue: values.target,
            visibility: 'shared',
          },
          display: {
            metric,
            unit: metric.unit ?? 'percent',
            referenceLabel: label,
            referenceDetail: null,
          },
        })
        .then(
          () => linkGoal({ id, metric: metric.key }),
          refused('Ziel konnte nicht gespeichert werden.'),
        );
    },
    updateValues,
    /** One of my goals into the season, then with these values. */
    adopt(goal: Goal, values: GoalValues) {
      void linkGoal(goal).then((linked) => {
        if (linked) updateValues(goal, values);
      });
    },
    link(goal: Pick<Goal, 'id' | 'metric'>) {
      void linkGoal(goal);
    },
    unlink(goal: Goal) {
      unlink
        .mutateAsync({ seasonId: season.id, goalId: goal.id })
        .catch(refused('Ziel konnte nicht aus der Saison genommen werden.'));
      showToast('Aus der Saison genommen', {
        label: 'Rückgängig',
        onAction: () => {
          void linkGoal(goal);
        },
      });
    },
  };
}

function LockedNote({ editable }: { editable: boolean }) {
  if (editable) return null;
  return (
    <p className="text-footnote text-text-muted">
      Deine Saisonziele sind festgeschrieben. Änderungen nur durch den Admin.
    </p>
  );
}

// ---------------------------------------------------------------------------
// 1 Rahmen
// ---------------------------------------------------------------------------

function FrameStep({
  season,
  header,
  onNext,
}: {
  season: Season;
  header: ReactNode;
  onNext: () => void;
}) {
  const [today] = useState(goalTodayKey);
  const { group } = useActiveGroup();
  const participants = useSeasonParticipants(season.id).data ?? [];
  const members = (useGroupMembers(group.id).data ?? []).filter((m) =>
    participants.some((p) => p.userId === m.userId),
  );
  const metrics = useGoalMetrics().data ?? [];
  const label = (key: string) => metrics.find((m) => m.key === key)?.label ?? key;
  const rules = seasonRulesLines(season.rules, label);
  return (
    <Screen
      header={header}
      title={season.name}
      hint={`${formatGoalPeriod(season.startsOn, season.endsOn, today)} · ${seasonWeekText(season)}`}
      footer={<NextButton onNext={onNext} />}
    >
      <ul className="flex flex-col divide-y divide-border rounded-card bg-surface-2">
        <li className="flex min-h-tap items-center px-4 py-2 text-body">
          {seasonCountdownText(season)}
        </li>
        {season.me?.lateEntry && (
          <Row
            label="Deine Ziele ab"
            value={formatGoalPeriod(season.me.startsOn, season.endsOn, today)}
          />
        )}
        {rules.map((line) => (
          <li key={line} className="flex min-h-tap items-center px-4 py-2 text-body">
            {line}
          </li>
        ))}
      </ul>
      <FieldGroup label={`Dabei (${String(season.participantCount)})`}>
        <div className="flex flex-wrap gap-2">
          {members.map((m) => (
            <span
              key={m.userId}
              className="flex items-center gap-2 rounded-pill bg-surface-2 py-1 pr-3 pl-1"
            >
              <Avatar profile={m} size="sm" />
              <span className="text-subhead">{m.displayName}</span>
            </span>
          ))}
        </div>
      </FieldGroup>
      <p className="text-footnote text-text-muted">
        {readyLocks(season, today)
          ? `${season.me?.lateEntry ? '' : 'Die Saison läuft schon – deine Ziele gelten trotzdem ab dem Saisonstart. '}Alles hier wird sofort gespeichert. Du kannst jederzeit aufhören und später weitermachen – bis du auf „Bereit“ tippst, bleibt alles änderbar. Pflicht ist nur das Trainingsziel.`
          : `Alles hier wird sofort gespeichert. Du kannst jederzeit aufhören und später weitermachen – bis ${shortDayText(startWindowUntil(season))} bleibt alles änderbar. Pflicht ist nur das Trainingsziel.`}
      </p>
    </Screen>
  );
}

function Row({ label, value }: { label: string; value: string }) {
  return (
    <li className="flex min-h-tap items-center gap-3 px-4 py-2">
      <span className="shrink-0 text-body">{label}</span>
      <span className="min-w-0 flex-1 text-right text-subhead text-text-muted tabular-nums">
        {value}
      </span>
    </li>
  );
}

// ---------------------------------------------------------------------------
// 2 Trainingsziel
// ---------------------------------------------------------------------------

function TrainingStep({
  season,
  header,
  onNext,
  editable,
}: {
  season: Season;
  header: ReactNode;
  onNext: () => void;
  editable: boolean;
}) {
  const mine = useMySeasonGoals(season);
  const metric = mine.metrics.find((m) => m.key === TRAININGS) ?? null;
  const goal = mine.linked.find((g) => g.metric === TRAININGS) ?? null;
  const existing =
    goal === null
      ? (mine.goals.find(
          (g) => g.metric === TRAININGS && g.archivedAt === null && g.phase !== 'ended',
        ) ?? null)
      : null;
  const baseline = useGoalStartSuggestion({ metric: TRAININGS }).data?.value ?? null;
  const [values, setValues] = useState<GoalValues | null>(null);
  // A running trainings goal of mine is taken over (it then runs over the season).
  const source = goal ?? existing;
  const shown: GoalValues = values ?? {
    start: null,
    target: source?.targetValue ?? null,
    min: source?.minValue ?? null,
  };
  const error = validateGoalValues(
    { key: TRAININGS, kind: 'rate' },
    { startValue: null, minValue: shown.min, targetValue: shown.target },
  );

  function save() {
    if (!editable) {
      onNext();
      return;
    }
    if (goal) mine.updateValues(goal, shown);
    else if (existing) mine.adopt(existing, shown);
    else if (metric) mine.createLinked(metric, noReference, { ...shown, start: baseline }, null);
    onNext();
  }

  return (
    <Screen
      header={header}
      title="Trainings pro Woche"
      hint={`Das Pflicht-Ziel der Saison. Ein Tag mit Training zählt einmal. ${
        baseline === null
          ? ''
          : `In den letzten 4 Wochen: Ø ${formatGoalValue(baseline, 'per_week')}.`
      }`}
      footer={
        editable ? (
          <Button size="lg" missing={error} onClick={save}>
            Weiter
          </Button>
        ) : (
          <NextButton onNext={onNext} />
        )
      }
    >
      <LockedNote editable={editable} />
      {existing && editable && (
        <p className="text-footnote text-text-muted">
          Dein laufendes Trainingsziel wird zum Saisonziel – es läuft dann über die Saison.
        </p>
      )}
      {editable ? (
        <GoalValuesEditor
          metric={TRAININGS}
          kind="rate"
          unit="per_week"
          values={shown}
          onChange={setValues}
        />
      ) : (
        goal && <GoalValuesLine goal={goal} />
      )}
      <p className="text-footnote text-text-muted">
        Das Mindestziel ist, worauf du dich festlegst – das Ziel, was du erreichen willst. Eine
        Woche zählt höchstens bis zum Ziel; Pausen machen die Woche kleiner.
      </p>
    </Screen>
  );
}

// ---------------------------------------------------------------------------
// 3 Weitere Ziele
// ---------------------------------------------------------------------------

function ExtraStep({
  season,
  header,
  onNext,
  editable,
}: {
  season: Season;
  header: ReactNode;
  onNext: () => void;
  editable: boolean;
}) {
  const mine = useMySeasonGoals(season);
  // Own stage targets of my season goals are saved through it (in the setup: the goals module).
  const frame = useSeasonGoalFrame(season);
  const extra = mine.linked.filter((g) => g.metric !== TRAININGS);
  const offered = mine.metrics.filter((m) => m.key !== TRAININGS && m.offered);
  const linkable = linkableGoals(mine.goals, mine.ids);
  const [creating, setCreating] = useState<string | null>(null);
  const [createOpen, setCreateOpen] = useState(false);
  const [shownId, setShownId] = useState<string | null>(null);
  const [detailOpen, setDetailOpen] = useState(false);
  const shown = mine.goals.find((g) => g.id === shownId) ?? null;

  return (
    <Screen
      header={header}
      title="Weitere Ziele"
      hint="Freiwillig: Gewicht, ein Bestwert oder ein Körpermaß – gezählt ab dem Saisonstart, sichtbar für die Gruppe."
      footer={<NextButton onNext={onNext} />}
    >
      <LockedNote editable={editable} />
      {extra.length > 0 && (
        <ul className="flex flex-col divide-y divide-border rounded-card bg-surface-2">
          {extra.map((goal) => (
            <li key={goal.id}>
              <button
                type="button"
                onClick={() => {
                  setShownId(goal.id);
                  setDetailOpen(true);
                }}
                className="flex min-h-tap w-full items-center gap-3 px-4 py-2.5 text-left active:bg-surface-3"
              >
                <span className="flex min-w-0 flex-1 flex-col">
                  <span className="truncate text-body">{goalTitle(goal)}</span>
                  <GoalValuesLine goal={goal} className="text-footnote" />
                </span>
                <ChevronRightIcon aria-hidden className="shrink-0 text-text-subtle" />
              </button>
            </li>
          ))}
        </ul>
      )}
      {editable && (
        <FieldGroup label="Ziel hinzufügen">
          <ul className="flex flex-col divide-y divide-border rounded-card bg-surface-2">
            {offered.map((m) => (
              <li key={m.key}>
                <button
                  type="button"
                  onClick={() => {
                    setCreating(m.key);
                    setCreateOpen(true);
                  }}
                  className="flex min-h-tap w-full items-center gap-3 px-4 py-2.5 text-left active:bg-surface-3"
                >
                  <span className="flex min-w-0 flex-1 flex-col">
                    <span className="text-body">{m.label}</span>
                    <span className="text-footnote text-text-muted">{m.description}</span>
                  </span>
                  <PlusIcon aria-hidden className="shrink-0 text-accent" />
                </button>
              </li>
            ))}
          </ul>
        </FieldGroup>
      )}
      {editable && linkable.length > 0 && (
        <FieldGroup label="Vorhandenes Ziel übernehmen">
          <ul className="flex flex-col divide-y divide-border rounded-card bg-surface-2">
            {linkable.map((goal) => (
              <li key={goal.id}>
                <button
                  type="button"
                  onClick={() => {
                    mine.link(goal);
                  }}
                  className="flex min-h-tap w-full items-center gap-3 px-4 py-2.5 text-left active:bg-surface-3"
                >
                  <span className="flex min-w-0 flex-1 flex-col">
                    <span className="truncate text-body">{goalTitle(goal)}</span>
                    <span className="text-footnote text-text-muted">
                      Läuft dann über die Saison und ist für die Gruppe sichtbar.
                    </span>
                  </span>
                  <PlusIcon aria-hidden className="shrink-0 text-accent" />
                </button>
              </li>
            ))}
          </ul>
        </FieldGroup>
      )}

      <GoalCreateFlow
        open={createOpen}
        onOpenChange={setCreateOpen}
        title="Saisonziel"
        preset={
          creating
            ? {
                metric: creating,
                startsOn: mine.startsOn,
                endsOn: season.endsOn,
                visibility: 'shared',
              }
            : null
        }
        onCreated={(id) => {
          const metric = creating ?? '';
          mine.link({ id, metric });
        }}
      />
      <GoalDetailSheet
        goal={shown}
        open={detailOpen}
        onOpenChange={setDetailOpen}
        frame={frame}
        footer={
          shown && editable ? (
            <Button
              variant="danger"
              fullWidth
              onClick={() => {
                setDetailOpen(false);
                mine.unlink(shown);
              }}
            >
              Aus der Saison nehmen
            </Button>
          ) : null
        }
      />
    </Screen>
  );
}

// ---------------------------------------------------------------------------
// 4 Habits
// ---------------------------------------------------------------------------

/** My habits in the season and the writes that keep them linked. */
function useMySeasonHabits(season: Season) {
  const userId = useUserId();
  const all = useSeasonHabits(season.id).data ?? [];
  const linked = all.filter((h) => h.userId === userId);
  const link = useLinkSeasonHabit();
  const unlink = useUnlinkSeasonHabit();
  const refused = (fallback: string) => (error: unknown) => {
    showToast(seasonErrorText(error) ?? fallback);
  };
  const linkHabit = (habitId: string, definition?: HabitDefinition) => {
    link
      .mutateAsync({ seasonId: season.id, habitId, ...(definition ? { definition } : {}) })
      .catch(refused('Habit konnte nicht in die Saison übernommen werden.'));
  };
  return {
    linked,
    of: (habitId: string) => linked.find((h) => h.habitId === habitId) ?? null,
    link: linkHabit,
    unlink(habitId: string, definition: HabitDefinition) {
      unlink
        .mutateAsync({ seasonId: season.id, habitId })
        .catch(refused('Habit konnte nicht aus der Saison genommen werden.'));
      showToast('Aus der Saison genommen', {
        label: 'Rückgängig',
        onAction: () => {
          linkHabit(habitId, definition);
        },
      });
    },
  };
}

function HabitsStep({
  season,
  header,
  onNext,
  editable,
}: {
  season: Season;
  header: ReactNode;
  onNext: () => void;
  editable: boolean;
}) {
  const habits = useMyHabits();
  const mine = useMySeasonHabits(season);
  const refresh = useRefreshSeasons();
  // undefined: closed · null: a new habit · a habit: its rule
  const [shown, setShown] = useState<Habit | null | undefined>(undefined);
  const list = (habits.data ?? []).filter((h) => !h.archived);
  const shownLink = shown ? mine.of(shown.id) : null;
  // After "Bereit" a rule can change only while an admin has opened it.
  const changeable = (habitId: string) =>
    editable || (mine.of(habitId)?.editOpenUntil ?? null) !== null;

  return (
    <Screen
      header={header}
      title="Habits"
      hint="Welche deiner Habits zählen in der Saison? Es zählt die Regel des Habits – z. B. Schlaf mindestens 7 Stunden. Ab „Bereit“ ist sie fest."
      footer={<NextButton onNext={onNext} />}
    >
      {!editable && (
        <p className="text-footnote text-text-muted">
          Deine Saison-Habits sind fest. Ein Admin kann eine Regel für 24 Stunden zur Änderung
          freigeben.
        </p>
      )}
      {habits.isPending ? null : (
        <ul className="flex flex-col divide-y divide-border rounded-card bg-surface-2">
          {list.map((habit) => {
            const link = mine.of(habit.id);
            const canOpen = changeable(habit.id);
            return (
              <li key={habit.id}>
                <button
                  type="button"
                  disabled={!canOpen}
                  onClick={() => {
                    setShown(habit);
                  }}
                  aria-pressed={link !== null}
                  className="flex min-h-tap w-full items-center gap-3 px-4 py-2.5 text-left active:bg-surface-3 disabled:active:bg-transparent"
                >
                  <span
                    aria-hidden
                    className={cn(
                      'flex size-6 shrink-0 items-center justify-center rounded-pill border',
                      link ? 'border-accent bg-accent text-on-accent' : 'border-text-subtle',
                    )}
                  >
                    {link && <CheckIcon className="size-4" strokeWidth={3} />}
                  </span>
                  <span className="flex min-w-0 flex-1 flex-col">
                    <span className="truncate text-body">{habit.current.name}</span>
                    <span className="truncate text-footnote text-text-muted">
                      {link?.editOpenUntil
                        ? seasonHabitEditText(link.editOpenUntil)
                        : seasonHabitRuleText({ definition: habit.current })}
                    </span>
                  </span>
                  {canOpen && (
                    <ChevronRightIcon aria-hidden className="shrink-0 text-text-subtle" />
                  )}
                </button>
              </li>
            );
          })}
          {editable && (
            <li>
              <button
                type="button"
                onClick={() => {
                  setShown(null);
                }}
                className="flex min-h-tap w-full items-center gap-3 px-4 py-2.5 text-left active:bg-surface-3"
              >
                <PlusIcon aria-hidden className="size-6 shrink-0 text-accent" />
                <span className="text-body">Neues Habit</span>
              </button>
            </li>
          )}
        </ul>
      )}
      <p className="text-footnote text-text-muted">
        Die Gruppe sieht Name und Regel und wie oft du sie schaffst – auch wenn das Habit selbst
        privat ist. Einzelne Tage sieht sie nur, wenn du das Habit teilst.
      </p>
      <HabitSheet
        open={shown !== undefined}
        onOpenChange={(open) => {
          if (!open) setShown(undefined);
        }}
        habit={shown ?? null}
        submitLabel={shownLink || !editable ? 'Speichern' : 'In die Saison'}
        actions={
          shown && shownLink && editable ? (
            <Button
              variant="ghost"
              onClick={() => {
                setShown(undefined);
                mine.unlink(shown.id, shown.current);
              }}
            >
              Nicht in der Saison
            </Button>
          ) : null
        }
        onSaved={(habitId, isNew) => {
          if (editable && !mine.of(habitId)) {
            mine.link(habitId, isNew || !shown ? undefined : shown.current);
          } else {
            void refresh();
          }
        }}
      />
    </Screen>
  );
}

// ---------------------------------------------------------------------------
// 5 Gewicht teilen
// ---------------------------------------------------------------------------

function ShareStep({ header, onNext }: { header: ReactNode; onNext: () => void }) {
  return (
    <Screen
      header={header}
      title="Gewicht teilen?"
      hint="Die Saison verlangt es nicht. Wer nicht teilt, fehlt im Gewichtsvergleich – ein Gewichtsziel zeigt der Gruppe trotzdem den Fortschritt in %."
      footer={<NextButton onNext={onNext} />}
    >
      <WeightShareChoice />
    </Screen>
  );
}

// ---------------------------------------------------------------------------
// 6 Rhythmen
// ---------------------------------------------------------------------------

function RhythmsStep({
  season,
  header,
  onNext,
}: {
  season: Season;
  header: ReactNode;
  onNext: () => void;
}) {
  const settings = useBodySettings().data;
  const save = useSaveBodySettings();
  const every = season.rules.checkinEveryWeeks;
  const rhythmSet = settings?.checkinEveryWeeks === every;
  const time = settings?.checkinReminderAt ?? DEFAULT_CHECKIN_TIME;

  function applyRhythm(at: string) {
    if (every === null) return;
    save.mutate(
      { checkinEveryWeeks: every, checkinReminderAt: at },
      {
        onError: () => {
          showToast('Rhythmus konnte nicht gespeichert werden.');
        },
      },
    );
  }

  return (
    <Screen
      header={header}
      title="Rhythmen"
      hint="Die Saison gibt vor, wie oft; Wochentag und Uhrzeit wählst du selbst."
      footer={
        <NextButton
          onNext={() => {
            if (every !== null && !rhythmSet) applyRhythm(time);
            onNext();
          }}
        />
      }
    >
      {season.rules.weighWeekly && (
        <FieldGroup label="Wiegen · jede Woche">
          <div className="flex flex-col gap-3">
            <WeighReminderFields />
            {settings && settings.weighReminderDays.length === 0 && (
              <p className="text-footnote text-text-muted">
                Wähl mindestens einen Tag – an dem erinnert dich die App.
              </p>
            )}
          </div>
        </FieldGroup>
      )}
      {every !== null && (
        <FieldGroup label={`Zwischenstand · alle ${String(every)} Wochen`}>
          <div className="flex min-h-tap items-center justify-between gap-3 rounded-card bg-surface-2 px-4 py-2">
            <span className="text-body">Erinnerung um</span>
            <input
              type="time"
              aria-label="Uhrzeit der Zwischenstand-Erinnerung"
              value={time}
              onChange={(event) => {
                if (event.target.value) applyRhythm(event.target.value);
              }}
              className="h-tap rounded-sm bg-surface-3 px-2 text-subhead tabular-nums"
            />
          </div>
          <p className="text-footnote text-text-muted">
            {rhythmSet
              ? 'Dein Rhythmus passt zur Saison.'
              : `Mit „Weiter“ stellt die App deinen Zwischenstand auf alle ${String(every)} Wochen.`}
          </p>
        </FieldGroup>
      )}
    </Screen>
  );
}

// ---------------------------------------------------------------------------
// 7 Zusammenfassung
// ---------------------------------------------------------------------------

function SummaryStep({
  season,
  header,
  onEdit,
  onDone,
}: {
  season: Season;
  header: ReactNode;
  onEdit: (step: SetupStep) => void;
  onDone: () => void;
}) {
  const mine = useMySeasonGoals(season);
  const habits = useMySeasonHabits(season);
  const ready = useSetSeasonReady();
  const label = (key: string) => mine.metrics.find((m) => m.key === key)?.label ?? key;
  const missing = season.me ? missingMetricsText(season.me.missingMetrics, label) : null;
  const isReady = season.me?.readyAt != null;
  const editable = canEditMySeasonGoals(season);
  // Late entrants and those catching up: "Bereit" locks the goals at once (no undo).
  const [today] = useState(goalTodayKey);
  const locksNow = readyLocks(season, today);

  function setReady(value: boolean) {
    // A promise: the flow closes right away, the answer still has to reach the toast.
    ready.mutateAsync({ seasonId: season.id, ready: value }).catch((error: unknown) => {
      showToast(seasonErrorText(error) ?? 'Konnte nicht gespeichert werden.');
    });
  }

  return (
    <Screen
      header={header}
      title="Übersicht"
      hint={editable ? setupDaysLeftText(season) : undefined}
      footer={
        editable ? (
          isReady ? (
            <>
              <p className="flex items-center justify-center gap-1.5 text-subhead">
                <CheckIcon aria-hidden className="text-accent" /> Du bist bereit
              </p>
              <Button
                variant="ghost"
                onClick={() => {
                  setReady(false);
                }}
              >
                Doch nicht bereit
              </Button>
            </>
          ) : (
            <>
              {locksNow && (
                <p className="text-center text-footnote text-text-muted">
                  {season.me?.lateEntry
                    ? 'Mit „Bereit“ werden deine Ziele festgeschrieben.'
                    : 'Die Saison läuft schon: Mit „Bereit“ werden deine Ziele sofort festgeschrieben.'}
                </p>
              )}
              <Button
                size="lg"
                missing={canMarkReady(season) ? null : (missing ?? 'Gerade nicht möglich.')}
                onClick={() => {
                  setReady(true);
                  onDone();
                  showToast(
                    `Bereit für „${season.name}“`,
                    locksNow
                      ? undefined
                      : {
                          label: 'Rückgängig',
                          onAction: () => {
                            setReady(false);
                          },
                        },
                  );
                }}
              >
                Bereit
              </Button>
            </>
          )
        ) : (
          <NextButton onNext={onDone} label="Fertig" />
        )
      }
    >
      {mine.linked.length === 0 ? (
        <p className="text-subhead text-text-muted">Noch keine Saisonziele.</p>
      ) : (
        <ul className="flex flex-col divide-y divide-border rounded-card bg-surface-2">
          {mine.linked.map((goal) => (
            <li key={goal.id}>
              <button
                type="button"
                onClick={() => {
                  onEdit(goal.metric === TRAININGS ? 'training' : 'extra');
                }}
                className="flex min-h-tap w-full items-center gap-3 px-4 py-2.5 text-left active:bg-surface-3"
              >
                <span className="flex min-w-0 flex-1 flex-col">
                  <span className="truncate text-body">{goalTitle(goal)}</span>
                  <GoalValuesLine goal={goal} className="text-footnote" />
                </span>
                <ChevronRightIcon aria-hidden className="shrink-0 text-text-subtle" />
              </button>
            </li>
          ))}
        </ul>
      )}
      {habits.linked.length > 0 && (
        <FieldGroup label="Habits">
          <ul className="flex flex-col divide-y divide-border rounded-card bg-surface-2">
            {habits.linked.map((habit) => (
              <li key={habit.habitId}>
                <button
                  type="button"
                  onClick={() => {
                    onEdit('habits');
                  }}
                  className="flex min-h-tap w-full items-center gap-3 px-4 py-2.5 text-left active:bg-surface-3"
                >
                  <span className="flex min-w-0 flex-1 flex-col">
                    <span className="truncate text-body">{habit.definition.name}</span>
                    <span className="truncate text-footnote text-text-muted">
                      {seasonHabitRuleText(habit)}
                      {seasonStarted(season) ? ` · ${seasonHabitQuotaText(habit)}` : ''}
                    </span>
                  </span>
                  <ChevronRightIcon aria-hidden className="shrink-0 text-text-subtle" />
                </button>
              </li>
            ))}
          </ul>
        </FieldGroup>
      )}
      {missing && <p className="text-footnote text-danger">{missing}</p>}
      {!locksNow && editable && (
        <p className="text-footnote text-text-muted">
          Bis {shortDayText(startWindowUntil(season))} kannst du alles noch ändern, also auch an den
          ersten drei Tagen der Saison. Danach sind die Ziele festgeschrieben.
        </p>
      )}
    </Screen>
  );
}
