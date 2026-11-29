import { describe, expect, it } from 'vitest';
import {
  applyWaypoints,
  comingWaypoints,
  hasOwnStageTargets,
  keptStageTargets,
  offersStageTargets,
  resetStagesText,
  stageNamesText,
  stageTargetRange,
  stageTargetRows,
  stageTargetStages,
} from './stageTargets';
import type { Goal, GoalLinePoint } from './types';

// 85 → 80 kg over 1.12.2026–30.4.2027 in stages ending 28.12., 25.1., 22.2., 22.3., 30.4.
const goal = {
  metricKind: 'level',
  valuesHidden: false,
  archivedAt: null,
  phase: 'running',
  startsOn: '2026-12-01',
  endsOn: '2027-04-30',
  startValue: 85,
  targetValue: 80,
} as Goal;
const stages = [
  { name: 'Etappe 1', label: 'Etappe 1 · bis 28.12.', endsOn: '2026-12-28' },
  { name: 'Etappe 2', label: 'Etappe 2 · bis 25.1.', endsOn: '2027-01-25' },
  { name: 'Etappe 3', label: 'Etappe 3 · bis 22.2.', endsOn: '2027-02-22' },
  { name: 'Etappe 4', label: 'Etappe 4 · bis 22.3.', endsOn: '2027-03-22' },
  { name: 'Etappe 5', label: 'Etappe 5 · bis 30.4.', endsOn: '2027-04-30' },
];
const knot = (onDate: string, value: number, waypoint = false): GoalLinePoint => ({
  onDate,
  value,
  waypoint,
  targetChange: false,
  targetBefore: null,
  targetAfter: null,
});
const line = [
  knot('2026-12-01', 85),
  knot('2026-12-28', 84, true),
  knot('2027-02-22', 82, true),
  knot('2027-04-30', 80),
];

describe('stageTargetStages / offersStageTargets', () => {
  it('lists the stages ending inside the period (the last ends with the goal)', () => {
    expect(stageTargetStages(goal, stages).map((s) => s.name)).toEqual([
      'Etappe 1',
      'Etappe 2',
      'Etappe 3',
      'Etappe 4',
    ]);
  });

  it('only for my running or coming level goals with a stage inside', () => {
    const targets = { stages, editableFrom: null, lockedNote: null, save: null };
    expect(offersStageTargets(goal, targets)).toBe(true);
    expect(offersStageTargets(goal, null)).toBe(false);
    expect(offersStageTargets({ ...goal, metricKind: 'rate' }, targets)).toBe(false);
    expect(offersStageTargets({ ...goal, valuesHidden: true }, targets)).toBe(false);
    expect(offersStageTargets({ ...goal, phase: 'ended' }, targets)).toBe(false);
    expect(offersStageTargets(goal, { ...targets, stages: stages.slice(4) })).toBe(false);
  });
});

describe('own targets on the line', () => {
  it('finds the coming ones and whether any stage not over has one', () => {
    expect(comingWaypoints(line, '2026-12-29')).toEqual([{ onDate: '2027-02-22', value: 82 }]);
    expect(comingWaypoints(line, null)).toEqual([]);
    expect(hasOwnStageTargets(goal, { stages }, line, '2027-01-10')).toBe(true);
    // Only the end of stage 1 (over): a pin, not "selbst festgelegt".
    expect(hasOwnStageTargets(goal, { stages }, line.slice(0, 2), '2027-01-10')).toBe(false);
  });

  it('replaces the waypoints from a day on, keeping the rest', () => {
    const next = applyWaypoints(line, [{ onDate: '2027-03-22', value: 81 }], '2026-12-29');
    expect(next.map((k) => [k.onDate, k.value, k.waypoint])).toEqual([
      ['2026-12-01', 85, false],
      ['2026-12-28', 84, true],
      ['2027-03-22', 81, true],
      ['2027-04-30', 80, false],
    ]);
    expect(applyWaypoints(line, [], '').filter((k) => k.waypoint)).toEqual([]);
  });

  it('gives each stage its value now and whether it can change', () => {
    const knots = line.map((k) => ({ onDate: k.onDate, value: k.value ?? 0 }));
    const rows = stageTargetRows(goal, { stages, editableFrom: '2026-12-29' }, knots, [
      { onDate: '2026-12-28', value: 84 },
      { onDate: '2027-02-22', value: 82 },
    ]);
    expect(rows.map((r) => [r.stage.name, r.value, r.own, r.editable])).toEqual([
      ['Etappe 1', 84, true, false],
      ['Etappe 2', 83, false, true],
      ['Etappe 3', 82, true, true],
      ['Etappe 4', 81.16, false, true],
    ]);
  });

  it('lies between start and target', () => {
    expect(stageTargetRange(goal)).toEqual({ min: 80, max: 85 });
    expect(stageTargetRange({ startValue: 100, targetValue: 110 })).toEqual({
      min: 100,
      max: 110,
    });
    expect(stageTargetRange({ startValue: null, targetValue: 80 })).toBeNull();
  });
});

describe('keptStageTargets', () => {
  // The line stands at 83.98 at the stage's start; coming own targets 83, 81.5 and 80.5.
  const coming = [
    { onDate: '2027-01-25', value: 83 },
    { onDate: '2027-02-22', value: 81.5 },
    { onDate: '2027-04-01', value: 80.5 },
  ];

  it('keeps what lies between the line today and the new target', () => {
    expect(keptStageTargets(coming, 83.98, 85, 81)).toEqual({
      kept: coming.slice(0, 2),
      reset: coming.slice(2),
    });
  });

  it('resets what lies behind the line (less than its progress) or beyond the target', () => {
    const behind = [{ onDate: '2027-01-25', value: 84.5 }];
    expect(keptStageTargets(behind, 83.98, 85, 81).reset).toEqual(behind);
    expect(keptStageTargets(coming, 83.98, 85, 82).kept).toEqual(coming.slice(0, 1));
  });

  it('a target behind the line today: only values between the two survive', () => {
    expect(keptStageTargets([{ onDate: 'x', value: 84.5 }], 84, 85, 84.8).kept).toEqual([]);
    expect(keptStageTargets([{ onDate: 'x', value: 84.5 }], 84, 85, 84.4).kept).toEqual([]);
  });

  it('without a known line nothing is kept', () => {
    expect(keptStageTargets(coming, null, 85, 81).kept).toEqual([]);
  });
});

describe('stage names', () => {
  it('says a shared first word once', () => {
    expect(stageNamesText(['Etappe 4'])).toBe('Etappe 4');
    expect(stageNamesText(['Etappe 4', 'Etappe 5'])).toBe('Etappe 4 und 5');
    expect(stageNamesText(['Etappe 3', 'Etappe 4', 'Etappe 5'])).toBe('Etappe 3, 4 und 5');
    expect(stageNamesText(['Etappe 3', 'Schluss'])).toBe('Etappe 3 und Schluss');
  });

  it('names the stages that became automatic again', () => {
    expect(
      resetStagesText(
        [
          { onDate: '2027-02-22', value: 81 },
          { onDate: '2027-03-22', value: 80 },
        ],
        stages,
      ),
    ).toBe('Etappe 3 und 4 wurden neu aufgeteilt');
    expect(resetStagesText([{ onDate: '2027-03-22', value: 80 }], stages)).toBe(
      'Etappe 4 wurde neu aufgeteilt',
    );
    expect(resetStagesText([], stages)).toBeNull();
  });
});
