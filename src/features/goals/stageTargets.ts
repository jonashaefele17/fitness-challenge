import { lineValueAt } from './goal';
import type {
  Goal,
  GoalFrameStageEnd,
  GoalFrameStageTargets,
  GoalLinePoint,
  GoalWaypoint,
} from './types';

/**
 * Own stage targets (8e-3): waypoints of a level goal's line on the last days of a frame's
 * stages. Pure helpers, the same rules as the database (adjust_season_goal and friends).
 */

type Knot = { onDate: string; value: number };

/** A stage in the list of own stage targets. */
export interface StageTargetRow {
  stage: GoalFrameStageEnd;
  /** Where the line is on the stage's last day (own target or automatic). null: unknown. */
  value: number | null;
  /** An own target is set for it. */
  own: boolean;
  /** It can be changed now. */
  editable: boolean;
}

/** The stages ending strictly inside the goal's period (the last one ends with the goal). */
export function stageTargetStages(
  goal: Pick<Goal, 'startsOn' | 'endsOn'>,
  stages: readonly GoalFrameStageEnd[],
): GoalFrameStageEnd[] {
  return stages.filter((s) => s.endsOn > goal.startsOn && s.endsOn < goal.endsOn);
}

/** Whether the detail offers own stage targets for a goal (level, mine, running or to come). */
export function offersStageTargets(
  goal: Pick<Goal, 'metricKind' | 'valuesHidden' | 'archivedAt' | 'phase' | 'startsOn' | 'endsOn'>,
  targets: GoalFrameStageTargets | null | undefined,
): targets is GoalFrameStageTargets {
  return (
    !!targets &&
    goal.metricKind === 'level' &&
    !goal.valuesHidden &&
    goal.archivedAt === null &&
    goal.phase !== 'ended' &&
    stageTargetStages(goal, targets.stages).length > 0
  );
}

/** The waypoints of a line (its knots marked as waypoint, with a value). */
export function lineWaypoints(line: readonly GoalLinePoint[] | undefined): GoalWaypoint[] {
  return (line ?? []).flatMap((k) =>
    k.waypoint && k.value !== null ? [{ onDate: k.onDate, value: k.value }] : [],
  );
}

/** Own targets that can be changed now: the waypoints dated from editableFrom on. */
export function comingWaypoints(
  line: readonly GoalLinePoint[] | undefined,
  editableFrom: string | null,
): GoalWaypoint[] {
  if (editableFrom === null) return [];
  return lineWaypoints(line).filter((w) => w.onDate >= editableFrom);
}

/**
 * Whether the goal has own targets on stages that are not over yet (the detail's row says
 * "selbst festgelegt"). A pin on an ended stage (the line held where it stood) does not count.
 */
export function hasOwnStageTargets(
  goal: Pick<Goal, 'startsOn' | 'endsOn'>,
  targets: Pick<GoalFrameStageTargets, 'stages'>,
  line: readonly GoalLinePoint[] | undefined,
  today: string,
): boolean {
  const ends = new Set(
    stageTargetStages(goal, targets.stages)
      .filter((s) => s.endsOn >= today)
      .map((s) => s.endsOn),
  );
  return lineWaypoints(line).some((w) => ends.has(w.onDate));
}

/**
 * The line with own targets replaced from `from` on (optimistic, and the preview while
 * editing): waypoints dated from `from` on give way to `points`; the start, the end, kinks
 * and earlier waypoints stay. The database recomputes the kinks' values afterwards.
 */
export function applyWaypoints(
  line: readonly GoalLinePoint[],
  points: readonly GoalWaypoint[],
  from: string,
): GoalLinePoint[] {
  const days = new Set(points.map((p) => p.onDate));
  const kept = line.filter((k) => !(k.waypoint && k.onDate >= from) && !days.has(k.onDate));
  const added: GoalLinePoint[] = points.map((p) => ({
    onDate: p.onDate,
    value: p.value,
    waypoint: true,
    targetChange: false,
    targetBefore: null,
    targetAfter: null,
  }));
  return [...kept, ...added].sort((a, b) =>
    a.onDate < b.onDate ? -1 : a.onDate > b.onDate ? 1 : 0,
  );
}

/** The rows of the list: every stage ending inside the period, with its value now. */
export function stageTargetRows(
  goal: Pick<Goal, 'startsOn' | 'endsOn'>,
  targets: Pick<GoalFrameStageTargets, 'stages' | 'editableFrom'>,
  knots: readonly Knot[] | null,
  waypoints: readonly GoalWaypoint[],
): StageTargetRow[] {
  const own = new Map(waypoints.map((w) => [w.onDate, w.value]));
  const from = targets.editableFrom;
  return stageTargetStages(goal, targets.stages).map((stage) => {
    const value = own.get(stage.endsOn) ?? (knots ? lineValueAt(knots, stage.endsOn) : null);
    return {
      stage,
      value,
      own: own.has(stage.endsOn),
      editable: from !== null && stage.endsOn >= from,
    };
  });
}

/** Where an own target may lie: from the start value to the target (both inclusive). */
export function stageTargetRange(
  goal: Pick<Goal, 'startValue' | 'targetValue'>,
): { min: number; max: number } | null {
  const { startValue: start, targetValue: target } = goal;
  if (start === null || target === null) return null;
  return { min: Math.min(start, target), max: Math.max(start, target) };
}

/**
 * When the target changes with own targets on coming stages, "Meine Etappenziele behalten":
 * those between the line's value at the stage's start and the new target (both inclusive,
 * and between start value and new target) stay, the others become automatic. "Neu
 * aufteilen" resets them all.
 */
export function keptStageTargets(
  coming: readonly GoalWaypoint[],
  lineAtStart: number | null,
  startValue: number | null,
  newTarget: number,
): { kept: GoalWaypoint[]; reset: GoalWaypoint[] } {
  const kept: GoalWaypoint[] = [];
  const reset: GoalWaypoint[] = [];
  const between = (v: number, a: number, b: number) => v >= Math.min(a, b) && v <= Math.max(a, b);
  for (const point of coming) {
    const fits =
      lineAtStart !== null &&
      startValue !== null &&
      between(point.value, lineAtStart, newTarget) &&
      between(point.value, startValue, newTarget);
    (fits ? kept : reset).push(point);
  }
  return { kept, reset };
}

/**
 * Names of stages in one phrase: "Etappe 4", "Etappe 4 und 5", "Etappe 3, 4 und 5" (a shared
 * first word is said once).
 */
export function stageNamesText(names: readonly string[]): string {
  if (names.length === 0) return '';
  const words = names.map((n) => n.split(' '));
  const first = words[0]?.[0];
  const shared = words.every((w) => w.length > 1 && w[0] === first);
  const parts = shared
    ? names.map((n, i) => (i === 0 ? n : n.slice(`${first ?? ''} `.length)))
    : [...names];
  if (parts.length === 1) return parts[0] ?? '';
  return `${parts.slice(0, -1).join(', ')} und ${parts.at(-1) ?? ''}`;
}

/** The stages whose own targets became automatic again: "Etappe 4 und 5 wurden neu aufgeteilt". */
export function resetStagesText(
  reset: readonly GoalWaypoint[],
  stages: readonly GoalFrameStageEnd[],
): string | null {
  const names = reset.flatMap((p) => {
    const stage = stages.find((s) => s.endsOn === p.onDate);
    return stage ? [stage.name] : [];
  });
  if (names.length === 0) return null;
  return `${stageNamesText(names)} ${names.length === 1 ? 'wurde' : 'wurden'} neu aufgeteilt`;
}
