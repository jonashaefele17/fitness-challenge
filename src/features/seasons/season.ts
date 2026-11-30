import { addGoalDays, type Goal } from '@/features/goals';
import type {
  CorrectSeasonGoalInput,
  CreateSeasonInput,
  Season,
  SeasonGoalLink,
  SeasonGoalsOfPerson,
  SeasonOverviewRow,
  SeasonPhase,
  SeasonStage,
  UpdateSeasonInput,
} from './types';

/** Whole days from `from` to `to` (local days "2026-12-01"; negative: before). */
export function daysBetween(from: string, to: string): number {
  return Math.round((Date.parse(`${to}T00:00:00Z`) - Date.parse(`${from}T00:00:00Z`)) / 86_400_000);
}

/** The phase on a day – the same rule as group_seasons in the database. */
export function seasonPhase(
  season: Pick<Season, 'setupOpensOn' | 'startsOn' | 'endsOn' | 'cancelledAt'>,
  today: string,
): SeasonPhase {
  if (season.cancelledAt !== null) return 'cancelled';
  if (today > season.endsOn) return 'ended';
  if (today >= season.startsOn) return 'running';
  if (today >= season.setupOpensOn) return 'setup';
  return 'announced';
}

/** Week x (while running, else null) of y – the same rule as group_seasons. */
export function seasonWeeks(
  startsOn: string,
  endsOn: string,
  today: string,
): { weekNumber: number | null; weekCount: number } {
  const weekCount = Math.floor(daysBetween(startsOn, endsOn) / 7) + 1;
  const running = today >= startsOn && today <= endsOn;
  return {
    weekNumber: running ? Math.floor(daysBetween(startsOn, today) / 7) + 1 : null,
    weekCount,
  };
}

/**
 * The stages of a season – the same rule as season_stages in the database: whole blocks of
 * stageWeeks weeks from the start, the last one ending with the season (it may be shorter).
 */
export function seasonStages(
  season: Pick<Season, 'startsOn' | 'endsOn' | 'stageWeeks'>,
): SeasonStage[] {
  const length = 7 * season.stageWeeks;
  if (length <= 0 || season.endsOn < season.startsOn) return [];
  const count = Math.floor(daysBetween(season.startsOn, season.endsOn) / length) + 1;
  return Array.from({ length: count }, (_, k) => {
    const startsOn = addGoalDays(season.startsOn, k * length);
    const end = addGoalDays(startsOn, length - 1);
    return { number: k + 1, startsOn, endsOn: end < season.endsOn ? end : season.endsOn };
  });
}

/** The days a later stage begins (stage 2 on): fine marks on a time axis. */
export function seasonStageStarts(
  season: Pick<Season, 'startsOn' | 'endsOn' | 'stageWeeks'>,
): string[] {
  return seasonStages(season)
    .slice(1)
    .map((stage) => stage.startsOn);
}

/** Stage x (while running, else null) of y with its last day – the same rule as group_seasons. */
export function seasonStageOn(
  season: Pick<Season, 'startsOn' | 'endsOn' | 'stageWeeks'>,
  today: string,
): { stageNumber: number | null; stageCount: number; stageEndsOn: string | null } {
  const stages = seasonStages(season);
  const current = stages.find((s) => today >= s.startsOn && today <= s.endsOn) ?? null;
  return {
    stageNumber: current?.number ?? null,
    stageCount: stages.length,
    stageEndsOn: current?.endsOn ?? null,
  };
}

/** Phase, weeks, stages and countdowns of a season for a day. */
function computed(
  season: Pick<Season, 'setupOpensOn' | 'startsOn' | 'endsOn' | 'cancelledAt' | 'stageWeeks'>,
  today: string,
) {
  return {
    phase: seasonPhase(season, today),
    ...seasonWeeks(season.startsOn, season.endsOn, today),
    ...seasonStageOn(season, today),
    daysUntilStart: daysBetween(today, season.startsOn),
    daysUntilEnd: daysBetween(today, season.endsOn),
  };
}

/**
 * The season the group is in: the running one, else the next one to come (setup or
 * announced), else the one that ended last; cancelled ones never. null: none.
 */
export function currentSeason(seasons: readonly Season[]): Season | null {
  const live = seasons.filter((s) => s.phase !== 'cancelled');
  const running = live.find((s) => s.phase === 'running');
  if (running) return running;
  const next = live
    .filter((s) => s.phase === 'setup' || s.phase === 'announced')
    .sort((a, b) => (a.startsOn < b.startsOn ? -1 : a.startsOn > b.startsOn ? 1 : 0))[0];
  if (next) return next;
  return (
    live
      .filter((s) => s.phase === 'ended')
      .sort((a, b) => (a.endsOn > b.endsOn ? -1 : a.endsOn < b.endsOn ? 1 : 0))[0] ?? null
  );
}

/**
 * Whether I can still set goals for the season: my goals are not locked (the database's
 * rule: locked once the season's start window is over and I am ready; late entrants once
 * ready), and
 * the setup is open or the season runs (catching up when I missed the start).
 */
export function canEditMySeasonGoals(season: Season): boolean {
  if (!season.me || season.me.locked) return false;
  if (season.phase === 'cancelled' || season.phase === 'ended') return false;
  return season.me.lateEntry || season.phase === 'setup' || season.phase === 'running';
}

/** Whether "Bereit" can be tapped: my setup is open and no required metric is missing. */
export function canMarkReady(season: Season): boolean {
  return canEditMySeasonGoals(season) && season.me?.missingMetrics.length === 0;
}

/** Whether my setup is open and I am not ready yet (Heute card, auto-open, block action). */
export function setupPending(season: Season): boolean {
  return canEditMySeasonGoals(season) && season.me?.readyAt === null;
}

/**
 * Whether I am catching up: the season runs, I am not a late entrant and my goals are not
 * locked – I was not ready at the start. "Bereit" then locks my goals at once.
 */
export function catchingUp(season: Season): boolean {
  return (
    season.phase === 'running' && season.me !== null && !season.me.lateEntry && !season.me.locked
  );
}

/**
 * The last day of the season's start window: its first 3 days (at most up to its end) stay
 * open like the setup. Keep in sync with private.season_member_locked.
 */
export function startWindowUntil(season: Pick<Season, 'startsOn' | 'endsOn'>): string {
  const day = addGoalDays(season.startsOn, 2);
  return day < season.endsOn ? day : season.endsOn;
}

/** Whether the season runs and is still in its start window on a day. */
export function inStartWindow(
  season: Pick<Season, 'phase' | 'startsOn' | 'endsOn'>,
  today: string,
): boolean {
  return season.phase === 'running' && today <= startWindowUntil(season);
}

/**
 * The Zwischenstand the running season asks me for on a day: from which day on one counts
 * and why. At my start always (the baseline for start values; asked during the start
 * window), later once per section of the rule "Zwischenstand alle x Wochen". null: nothing
 * to ask (not running, not taking part, no rule after the start window).
 */
export function seasonCheckinRequest(
  season: Pick<Season, 'phase' | 'endsOn' | 'rules' | 'me'>,
  today: string,
): { from: string; text: string } | null {
  if (season.phase !== 'running' || !season.me) return null;
  const start = season.me.startsOn;
  if (today < start) return null;
  const days = Math.round((Date.parse(today) - Date.parse(start)) / 86_400_000);
  const weeks = season.rules.checkinEveryWeeks;
  if (weeks === null) {
    return days <= 2 ? { from: start, text: 'zum Saisonstart' } : null;
  }
  const section = Math.floor(days / (7 * weeks));
  return section === 0
    ? { from: start, text: 'zum Saisonstart' }
    : { from: addGoalDays(start, section * 7 * weeks), text: 'für die Saison fällig' };
}

/**
 * The weigh-in the running season asks me for on a day: at my start (during the start
 * window), as the baseline for a weight goal's start value. Later weeks follow my own
 * weigh days. null: nothing to ask.
 */
export function seasonWeighRequest(
  season: Pick<Season, 'phase' | 'me'>,
  today: string,
): { from: string; text: string } | null {
  if (season.phase !== 'running' || !season.me) return null;
  const start = season.me.startsOn;
  if (today < start || today > addGoalDays(start, 2)) return null;
  return { from: start, text: 'zum Saisonstart' };
}

/**
 * Whether "Bereit" locks my goals at once: I entered late, or the season runs and its start
 * window is over.
 */
export function readyLocks(
  season: Pick<Season, 'phase' | 'me' | 'startsOn' | 'endsOn'>,
  today: string,
): boolean {
  return (
    (season.me?.lateEntry ?? false) || (season.phase === 'running' && !inStartWindow(season, today))
  );
}

/** How a new season shows until the database has computed it (optimistic create). */
export function draftSeason(
  input: CreateSeasonInput,
  context: {
    groupId: string;
    userId: string;
    today: string;
    timeZone: string;
    /** The group's members (participants by default). */
    memberIds: readonly string[];
    /** The default required metrics (the database's) when the input has none. */
    defaultRequiredMetrics: readonly string[];
  },
): Season {
  const participants = input.participants ?? context.memberIds;
  const requiredMetrics = [...(input.requiredMetrics ?? context.defaultRequiredMetrics)];
  const dates = {
    setupOpensOn: input.setupOpensOn ?? context.today,
    startsOn: input.startsOn,
    endsOn: input.endsOn,
    cancelledAt: null,
    stageWeeks: input.stageWeeks,
  };
  const takesPart = participants.includes(context.userId);
  return {
    id: input.id,
    groupId: context.groupId,
    name: input.name.trim(),
    ...dates,
    rules: {
      weighWeekly: input.weighWeekly,
      checkinEveryWeeks: input.checkinEveryWeeks,
      requiredMetrics,
    },
    timeZone: context.timeZone,
    createdBy: context.userId,
    createdAt: new Date().toISOString(),
    ...computed(dates, context.today),
    participantCount: participants.length,
    readyCount: 0,
    me: takesPart
      ? {
          startsOn: input.startsOn,
          lateEntry: false,
          readyAt: null,
          locked: false,
          missingMetrics: requiredMetrics,
          windowOpenUntil: null,
        }
      : null,
  };
}

/** A season with an update applied (optimistic; the database recomputes the rest). */
export function applySeasonUpdate(season: Season, input: UpdateSeasonInput, today: string): Season {
  const dates = {
    setupOpensOn: input.setupOpensOn,
    startsOn: input.startsOn,
    endsOn: input.endsOn,
    cancelledAt: season.cancelledAt,
    stageWeeks: input.stageWeeks,
  };
  return {
    ...season,
    name: input.name.trim(),
    ...dates,
    rules: {
      weighWeekly: input.weighWeekly,
      checkinEveryWeeks: input.checkinEveryWeeks,
      requiredMetrics: [...input.requiredMetrics],
    },
    ...computed(dates, today),
    me: season.me && {
      ...season.me,
      startsOn: season.me.lateEntry ? season.me.startsOn : input.startsOn,
    },
  };
}

/** The update that brings a season back to how it was ("Rückgängig" after changing it). */
export function seasonUpdateOf(season: Season): UpdateSeasonInput {
  return {
    seasonId: season.id,
    name: season.name,
    startsOn: season.startsOn,
    endsOn: season.endsOn,
    setupOpensOn: season.setupOpensOn,
    weighWeekly: season.rules.weighWeekly,
    checkinEveryWeeks: season.rules.checkinEveryWeeks,
    requiredMetrics: [...season.rules.requiredMetrics],
    stageWeeks: season.stageWeeks,
  };
}

/** A season with my ready state changed (optimistic). */
export function applyReady(season: Season, ready: boolean, now: string, today: string): Season {
  if (!season.me) return season;
  const wasReady = season.me.readyAt !== null;
  return {
    ...season,
    readyCount: season.readyCount + (ready === wasReady ? 0 : ready ? 1 : -1),
    me: {
      ...season.me,
      readyAt: ready ? (season.me.readyAt ?? now) : null,
      // Ready locks once the start window is over (catching up) and for a late entrant.
      locked: season.me.locked || (ready && readyLocks(season, today)),
    },
  };
}

/**
 * The required metrics still missing when my season goals are these metrics (optimistic
 * after linking or unlinking), in the season's order.
 */
export function missingMetrics(
  requiredMetrics: readonly string[],
  goalMetrics: readonly string[],
): string[] {
  return requiredMetrics.filter((metric) => !goalMetrics.includes(metric));
}

/**
 * The season goals per participant, in the participants' order: each person's linked goals
 * as the goals module returns them (people without goals get an empty list; a goal not
 * loaded yet is left out).
 */
export function seasonGoalsByPerson(
  participantIds: readonly string[],
  links: readonly SeasonGoalLink[],
  goalsOf: (userId: string) => readonly Goal[] | undefined,
): SeasonGoalsOfPerson[] {
  return participantIds.map((userId) => {
    const ids = new Set(links.filter((l) => l.userId === userId).map((l) => l.goalId));
    return {
      userId,
      goals: (goalsOf(userId) ?? []).filter((goal) => ids.has(goal.id)),
    };
  });
}

/**
 * The correction that puts a goal's values back as they were ("Rückgängig" after an admin
 * correction). null when the values are hidden from me (weight not shared in kg, body
 * measurements) or there is no target.
 */
export function correctionUndoOf(goal: Goal): CorrectSeasonGoalInput | null {
  if (goal.valuesHidden || goal.targetValue === null) return null;
  return {
    goalId: goal.id,
    startValue: goal.startValue,
    minValue: goal.minValue,
    targetValue: goal.targetValue,
  };
}

/**
 * Where everyone should be on a day by the season's clock: 0 % at the start, 100 % at the
 * end, straight in between (clamped).
 */
export function seasonTargetPct(season: Pick<Season, 'startsOn' | 'endsOn'>, day: string): number {
  const length = daysBetween(season.startsOn, season.endsOn);
  if (length <= 0) return 100;
  return Math.min(100, Math.max(0, (daysBetween(season.startsOn, day) / length) * 100));
}

/** How many strength goals (exercise best) a participant has in the season. */
export function strengthGoalCount(row: Pick<SeasonOverviewRow, 'goals'>): number {
  return row.goals.filter((goal) => goal.metric === 'exercise_best').length;
}

/** Whether "Kraft" is worth a view: at least two participants have a strength goal. */
export function hasStrengthComparison(
  rows: readonly Pick<SeasonOverviewRow, 'goals'>[] | undefined,
): boolean {
  return (rows ?? []).filter((row) => strengthGoalCount(row) > 0).length >= 2;
}

/** Me first, then the others in their order. */
export function meFirst<T extends { userId: string }>(rows: readonly T[], userId: string): T[] {
  return [...rows.filter((r) => r.userId === userId), ...rows.filter((r) => r.userId !== userId)];
}
