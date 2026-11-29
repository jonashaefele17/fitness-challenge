import type { Goal, GoalStatus, GoalUnit } from '@/features/goals';
import type { HabitDefinition } from '@/features/habits';

/**
 * Seasons (8b): a frame of a group – name, period, setup phase, participants, rules and the
 * goals fixed for that period. Phase, weeks, lock and setup state are computed in SQL
 * (group_seasons, season_participants); the frontend formats them.
 */

/**
 * announced: setup not open yet · setup: participants set their goals (until the start) ·
 * running · ended (after the end date) · cancelled.
 */
export type SeasonPhase = 'announced' | 'setup' | 'running' | 'ended' | 'cancelled';

/** The rules of a season (stored only; adherence is counted in 8c). */
export interface SeasonRules {
  /** Weigh every week. */
  weighWeekly: boolean;
  /** A Zwischenstand every x weeks; null: no rule. */
  checkinEveryWeeks: number | null;
  /** Goal metric keys every participant needs before "Bereit". */
  requiredMetrics: string[];
}

/** My own state in a season (only when I take part). */
export interface MySeasonState {
  /** My season goals start here: the season's start, or my own as a late entrant. */
  startsOn: string;
  /** Added on or after the start: own setup until ready. */
  lateEntry: boolean;
  readyAt: string | null;
  /** My season goals can no longer be changed (from the start; late entrants once ready). */
  locked: boolean;
  /** Required metrics I have no season goal for yet (empty: "Bereit" possible). */
  missingMetrics: string[];
  /**
   * While my adjustment window is open (the first 3 days of stage 2 on, I am locked): its
   * last day. Then I may change target and minimum of my season goals and the rules of my
   * season habits. null: closed.
   */
  windowOpenUntil: string | null;
}

export interface Season {
  id: string;
  groupId: string;
  name: string;
  setupOpensOn: string;
  startsOn: string;
  endsOn: string;
  rules: SeasonRules;
  /** Which local day it is for the season (start, lock, pushes). */
  timeZone: string;
  createdBy: string | null;
  cancelledAt: string | null;
  createdAt: string;
  /** As of the day the list was loaded for. */
  phase: SeasonPhase;
  /** While running: week 1 … weekCount; null otherwise. */
  weekNumber: number | null;
  weekCount: number;
  /** Stages of this many whole weeks from the start (2 … 8; the last may be shorter). */
  stageWeeks: number;
  /** While running: stage 1 … stageCount and its last day; null otherwise. */
  stageNumber: number | null;
  stageCount: number;
  stageEndsOn: string | null;
  /** startsOn − today (negative once started). */
  daysUntilStart: number;
  /** endsOn − today (negative once ended). */
  daysUntilEnd: number;
  participantCount: number;
  readyCount: number;
  /** null: I do not take part. */
  me: MySeasonState | null;
}

/** A participant with their setup state (season_participants). */
export interface SeasonParticipant {
  userId: string;
  startsOn: string;
  lateEntry: boolean;
  readyAt: string | null;
  addedAt: string;
  locked: boolean;
  missingMetrics: string[];
  /** Season goals (not archived). */
  goalCount: number;
}

/** Which goal of whom belongs to a season (season_goals). */
export interface SeasonGoalLink {
  seasonId: string;
  userId: string;
  goalId: string;
}

/** A participant's season goals with their figures (from the goals module, masked as usual). */
export interface SeasonGoalsOfPerson {
  userId: string;
  goals: Goal[];
}

/**
 * A habit that counts in a season with its own rule (season_habits_overview). The group
 * sees name, rule and how it went, also when the habit itself is private.
 */
export interface SeasonHabit {
  userId: string;
  habitId: string;
  /** The rule valid today (time of day is not part of it). */
  definition: HabitDefinition;
  /** Days (weekly habits: ended weeks) counted since the participant's start, and met. */
  counted: number;
  met: number;
  /** 0 … 100; null: nothing counted yet. */
  quotaPct: number | null;
  countUnit: 'days' | 'weeks';
  /** The rule is fixed now (season running, participant locked). */
  locked: boolean;
  /** An admin opened the rule for one change until then; null: not open. */
  editOpenUntil: string | null;
}

/** A season goal as a dot in the overview (status only, never values). */
export interface SeasonGoalDot {
  goalId: string;
  metric: string;
  /** null: nothing measured yet. */
  status: GoalStatus | null;
  onTrack: boolean | null;
}

/** Done out of what counts so far (a season rule). */
export interface SeasonRuleCount {
  done: number;
  due: number;
}

/**
 * How a participant is doing in a season, at a glance (season_overview). Counts and
 * statuses only – no kg, cm or habit names.
 */
export interface SeasonOverviewRow {
  userId: string;
  startsOn: string;
  /** The trainings goal: finished weeks that count / with the weekly target reached; null: no such goal. */
  trainingWeeks: { counted: number; met: number } | null;
  /** Every season goal, in the metrics' order. */
  goals: SeasonGoalDot[];
  habitCount: number;
  /** Mean quota of the season habits, 0 … 100; null: nothing counted yet. */
  habitQuotaPct: number | null;
  /** Rule "weigh weekly": weeks weighed / weeks that count; null: the season has no such rule. */
  weighed: SeasonRuleCount | null;
  /** Rule "Zwischenstand every x weeks": check-ins made / due; null: no such rule. */
  checkins: SeasonRuleCount | null;
}

/** A participant's mean goal progress (level goals, 0 … 100 %) on a day (season_progress_weeks). */
export interface SeasonProgressPoint {
  userId: string;
  onDate: string;
  progressPct: number;
}

/** A participant's quota of their season habits in a calendar week (season_habit_weeks). */
export interface SeasonHabitWeek {
  userId: string;
  /** The week's Monday. */
  weekStart: string;
  /** 0 … 100. */
  quotaPct: number;
}

/** A participant's mean increase over their strength goals on a day, in % (season_strength_weeks). */
export interface SeasonStrengthPoint {
  userId: string;
  onDate: string;
  strengthPct: number;
}

/** A season goal in a participant's stage recap (season_stage_recap; masked as goal_progress). */
export interface SeasonRecapGoal {
  goalId: string;
  metric: string;
  metricLabel: string;
  /** Exercise name or measurement label; null without a reference. */
  referenceLabel: string | null;
  unit: GoalUnit;
  reps: number | null;
  /** kg / cm left out for me: stageTarget and value are null. */
  valuesHidden: boolean;
  /** Levels: the goal line on the stage's last day; trainings: the weekly target. */
  stageTarget: number | null;
  /** Levels: the value on the stage's last day. */
  value: number | null;
  /** The stage target reached; null: nothing to judge (no value, no finished week). */
  reached: boolean | null;
  /** The goal's status at the stage's end. */
  status: GoalStatus | null;
  /** Trainings: finished weeks of the stage that count, and with the weekly target met. */
  weeks: { counted: number; met: number } | null;
}

/** A participant's recap of a stage (season_stage_recap). */
export interface SeasonStageRecap {
  goals: SeasonRecapGoal[];
  /** null: no season habits. quotaPct null: nothing counted in the stage. */
  habits: { count: number; quotaPct: number | null } | null;
}

/** A day a participant's level season goal changed its rule (the overview marks it). */
export interface SeasonGoalAdjustment {
  userId: string;
  goalId: string;
  onDate: string;
}

/** What useAdjustSeasonGoal takes: target and minimum only (inside my window). */
export interface AdjustSeasonGoalInput {
  goalId: string;
  minValue: number | null;
  targetValue: number;
  /** Own targets of coming stages: keep those that still fit (true) or split anew (default). */
  keepStageTargets?: boolean;
  /** The current stage's first day (for showing the line at once). */
  stageStartsOn?: string;
}

/** What useCreateSeason takes. */
export interface CreateSeasonInput {
  /** Client-generated (crypto.randomUUID()). */
  id: string;
  name: string;
  startsOn: string;
  endsOn: string;
  /** null / left out: today. */
  setupOpensOn?: string | null;
  /** null / left out: all group members. */
  participants?: string[] | null;
  weighWeekly: boolean;
  checkinEveryWeeks: number | null;
  /** Left out: the default (trainings per week). */
  requiredMetrics?: string[];
  /** Stage length in weeks (2 … 8). */
  stageWeeks: number;
}

/** A stage of a season (computed: whole weeks from the start, the last may be shorter). */
export interface SeasonStage {
  number: number;
  startsOn: string;
  endsOn: string;
}

/** What useUpdateSeason takes: the full new state (after the start only the name may differ). */
export interface UpdateSeasonInput {
  seasonId: string;
  name: string;
  startsOn: string;
  endsOn: string;
  setupOpensOn: string;
  weighWeekly: boolean;
  checkinEveryWeeks: number | null;
  requiredMetrics: string[];
  stageWeeks: number;
}

/** What useAddSeasonParticipant takes. */
export interface AddSeasonParticipantInput {
  seasonId: string;
  userId: string;
  /** After the start: the late entrant's own start (default today). */
  startsOn?: string | null;
}

/** What useCorrectSeasonGoal takes (group admins, locked season goals only). */
export interface CorrectSeasonGoalInput {
  goalId: string;
  startValue: number | null;
  minValue: number | null;
  targetValue: number;
  /** Default: the goal's start (the correction applies to the whole season). */
  validFrom?: string | null;
}

export type SeasonDayMarkerKind = 'season_start' | 'season_end';

/** A group's special day from its seasons (season_day_markers). */
export interface SeasonDayMarker {
  onDate: string;
  kind: SeasonDayMarkerKind;
  seasonId: string;
  seasonName: string;
}
