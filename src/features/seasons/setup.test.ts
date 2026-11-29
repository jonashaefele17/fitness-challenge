import { describe, expect, it } from 'vitest';
import type { Goal } from '@/features/goals';
import {
  linkableGoals,
  myGoalIds,
  newSeasonDraft,
  nextMonday,
  seasonGoalAdjust,
  seasonGoalFrame,
  seasonStageTargets,
  setupDaysLeftText,
  setupSteps,
  validateSeasonDraft,
} from './setup';
import type { Season } from './types';

const season = {
  id: 's1',
  name: 'Winterform',
  phase: 'setup',
  daysUntilStart: 5,
  startsOn: '2026-12-07',
  endsOn: '2027-01-31',
  stageWeeks: 4,
  stageNumber: null,
  stageCount: 2,
  stageEndsOn: null,
  rules: { weighWeekly: true, checkinEveryWeeks: 4, requiredMetrics: ['trainings_per_week'] },
  me: {
    startsOn: '2026-12-07',
    lateEntry: false,
    readyAt: null,
    locked: false,
    missingMetrics: ['trainings_per_week'],
  },
} as unknown as Season;

describe('setupSteps', () => {
  it('asks for rhythms only when a rule needs them', () => {
    expect(setupSteps(season.rules)).toEqual([
      'frame',
      'training',
      'extra',
      'habits',
      'share',
      'rhythms',
      'summary',
    ]);
    expect(
      setupSteps({ weighWeekly: false, checkinEveryWeeks: null, requiredMetrics: [] }),
    ).not.toContain('rhythms');
  });
});

describe('nextMonday', () => {
  it('is the Monday after today, never today', () => {
    expect(nextMonday('2026-11-27')).toBe('2026-11-30'); // Friday
    expect(nextMonday('2026-11-29')).toBe('2026-11-30'); // Sunday
    expect(nextMonday('2026-11-30')).toBe('2026-12-07'); // Monday
  });
});

describe('validateSeasonDraft', () => {
  const today = '2026-11-27';
  const draft = { ...newSeasonDraft(today, ['a', 'b']), name: 'Winterform' };

  it('starts next Monday for six months with everyone', () => {
    expect(draft.startsOn).toBe('2026-11-30');
    expect(draft.endsOn).toBe('2027-05-29');
    expect(draft.setupOpensOn).toBe(today);
    expect(draft.participants).toEqual(['a', 'b']);
    expect(draft.stageWeeks).toBe(4);
    expect(validateSeasonDraft(draft, today, { started: false, creating: true })).toBeNull();
  });

  it('says what is wrong', () => {
    const check = (patch: Partial<typeof draft>) =>
      validateSeasonDraft({ ...draft, ...patch }, today, { started: false, creating: true });
    expect(check({ name: ' ' })).toBe('Gib der Saison einen Namen.');
    expect(check({ startsOn: '2026-11-26' })).toMatch(/Vergangenheit/);
    expect(check({ endsOn: '2026-11-30' })).toMatch(/Ende/);
    expect(check({ setupOpensOn: '2026-12-01' })).toMatch(/Einrichten/);
    expect(check({ participants: [] })).toMatch(/Person/);
  });

  it('after the start only checks the name', () => {
    expect(
      validateSeasonDraft({ ...draft, startsOn: '2026-01-01' }, today, {
        started: true,
        creating: false,
      }),
    ).toBeNull();
  });
});

describe('seasonGoalFrame', () => {
  it('fixes the period and locks with a reason once locked', () => {
    expect(seasonGoalFrame(season)).toEqual({
      tag: 'Saison',
      name: 'Saison „Winterform“',
      periodFixed: true,
      lockedNote: null,
      stage: null,
      stageStarts: ['2027-01-04'],
    });
    const running = { ...season, phase: 'running', stageNumber: 2, stageEndsOn: '2027-01-31' };
    expect(seasonGoalFrame(running as Season).stage).toEqual({
      label: 'Etappe 2 von 2 · bis 31.1.',
      endsOn: '2027-01-31',
    });
    const locked = { ...season, me: { ...season.me, locked: true } } as Season;
    expect(seasonGoalFrame(locked).lockedNote).toBe(
      // The day after the start window (the first 3 days).
      'Seit dem 10.12. fest. Änderungen nur durch den Admin.',
    );
    const late = { ...season, me: { ...season.me, locked: true, lateEntry: true } } as Season;
    expect(seasonGoalFrame(late).lockedNote).toMatch(/bereit/);
    // Ready inside the start window: locked with everyone else.
    const inWindow = {
      ...season,
      startsOn: '2026-12-07',
      me: { ...season.me, locked: true, readyAt: '2026-12-09T12:00:00Z' },
    } as Season;
    expect(seasonGoalFrame(inWindow).lockedNote).toMatch(/Seit dem 10\.12\./);
    // Caught up: ready (noon, any time zone) after the start window.
    const caughtUp = {
      ...season,
      startsOn: '2026-12-07',
      me: { ...season.me, locked: true, readyAt: '2026-12-11T12:00:00Z' },
    } as Season;
    expect(seasonGoalFrame(caughtUp).lockedNote).toMatch(/bereit/);
  });
});

describe('seasonGoalAdjust', () => {
  const save = () => Promise.resolve();
  const inWindow = {
    ...season,
    phase: 'running',
    stageNumber: 2,
    stageEndsOn: '2027-01-31',
    me: { ...season.me, locked: true, windowOpenUntil: '2027-01-06' },
  } as Season;

  it('opens target and minimum from the stage on while my window is open', () => {
    const adjust = seasonGoalAdjust(inWindow, '2027-01-05', save);
    expect(adjust?.note).toBe('Im Anpassungsfenster (noch 2 Tage): Ziel und Mindestziel');
    expect(adjust?.hint).toBe(
      'Gilt ab Etappe 2 (ab 4.1.) – die Zeit davor zählt nach den alten Werten.',
    );
    expect(seasonGoalFrame(inWindow, '2027-01-06', save).adjust?.note).toMatch(/nur noch heute/);
  });

  it('stays closed without a window, after it, when not locked or without a way to save', () => {
    const closed = { ...inWindow, me: { ...inWindow.me, windowOpenUntil: null } } as Season;
    expect(seasonGoalAdjust(closed, '2027-01-05', save)).toBeNull();
    expect(seasonGoalAdjust(inWindow, '2027-01-07', save)).toBeNull();
    const free = { ...inWindow, me: { ...inWindow.me, locked: false } } as Season;
    expect(seasonGoalAdjust(free, '2027-01-05', save)).toBeNull();
    expect(seasonGoalFrame(inWindow, '2027-01-05')).not.toHaveProperty('adjust');
  });
});

describe('seasonStageTargets', () => {
  const saves = { setup: () => Promise.resolve(), window: () => Promise.resolve() };
  const running = {
    ...season,
    phase: 'running',
    stageNumber: 2,
    stageEndsOn: '2027-01-31',
    me: { ...season.me, locked: true, windowOpenUntil: null },
  } as Season;

  it('lists the stages; in my setup all of them can change (through the setup save)', () => {
    const targets = seasonStageTargets(season, '2026-12-02', saves);
    expect(targets.stages).toEqual([
      { name: 'Etappe 1', label: 'Etappe 1 · bis 3.1.', endsOn: '2027-01-03' },
      { name: 'Etappe 2', label: 'Etappe 2 · bis 31.1.', endsOn: '2027-01-31' },
    ]);
    expect(targets.editableFrom).toBe('2026-12-07');
    expect(targets.save).toBe(saves.setup);
    expect(seasonStageTargets(season, '2026-12-02').save).toBeNull();
  });

  it('in my window from the current stage on (through the window save)', () => {
    const inWindow = { ...running, me: { ...running.me, windowOpenUntil: '2027-01-06' } };
    const targets = seasonStageTargets(inWindow as Season, '2027-01-05', saves);
    expect(targets.editableFrom).toBe('2027-01-04');
    expect(targets.save).toBe(saves.window);
  });

  it('otherwise read only, with when it opens again', () => {
    const stage1 = { ...running, stageNumber: 1, stageEndsOn: '2027-01-03' } as Season;
    expect(seasonStageTargets(stage1, '2026-12-20', saves)).toMatchObject({
      editableFrom: null,
      save: null,
      lockedNote: 'Fest bis zum nächsten Anpassungsfenster (ab 4.1.).',
    });
    expect(seasonStageTargets(running, '2027-01-20', saves).lockedNote).toBe(
      'Fest bis zum Saisonende.',
    );
  });

  it('is part of the frame when a day is given', () => {
    expect(seasonGoalFrame(season, '2026-12-02').stageTargets?.stages).toHaveLength(2);
  });
});

describe('linkableGoals', () => {
  const goal = (patch: Partial<Goal>) =>
    ({ id: 'g', metric: 'body_weight', archivedAt: null, phase: 'running', ...patch }) as Goal;
  it('offers my running goals that are not in the season and not asked for elsewhere', () => {
    const goals = [
      goal({ id: 'weight' }),
      goal({ id: 'linked' }),
      goal({ id: 'ended', phase: 'ended' }),
      goal({ id: 'archived', archivedAt: '2026-11-01' }),
      goal({ id: 'trainings', metric: 'trainings_per_week' }),
      goal({ id: 'habit', metric: 'habit_rate' }),
    ];
    const ids = myGoalIds([{ seasonId: 's1', userId: 'me', goalId: 'linked' }], 'me');
    expect(linkableGoals(goals, ids).map((g) => g.id)).toEqual(['weight']);
  });
});

describe('setupDaysLeftText', () => {
  it('counts the days to the start', () => {
    expect(setupDaysLeftText({ daysUntilStart: 5, phase: 'setup' })).toBe(
      'Noch 5 Tage bis zum Start',
    );
    expect(setupDaysLeftText({ daysUntilStart: 1, phase: 'setup' })).toBe(
      'Noch 1 Tag bis zum Start',
    );
    expect(setupDaysLeftText({ daysUntilStart: 0, phase: 'setup' })).toBe('Start heute');
    expect(setupDaysLeftText({ daysUntilStart: 0, phase: 'running' })).toBe(
      'Die Saison läuft schon',
    );
    expect(setupDaysLeftText({ daysUntilStart: -3, phase: 'running' })).toBe(
      'Die Saison läuft schon',
    );
  });
});
