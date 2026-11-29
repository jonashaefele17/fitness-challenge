import { useState, type ReactNode } from 'react';
import { cn, showToast } from '@/shared/lib';
import { Button, ChevronRightIcon, Sheet } from '@/shared/ui';
import { useGoalLine } from '../api/useGoals';
import { todayKey } from '../dates';
import { formatGoalTarget } from '../format';
import { lineKnots, lineValueAt } from '../goal';
import {
  applyWaypoints,
  comingWaypoints,
  hasOwnStageTargets,
  lineWaypoints,
  stageTargetRange,
  stageTargetRows,
  stageTargetStages,
  type StageTargetRow,
} from '../stageTargets';
import type { Goal, GoalFrameStageTargets, GoalWaypoint } from '../types';
import { snapToStep, unitCaption, wheelStep } from '../view';
import { GoalValueWheel } from './GoalBits';

/** The quiet row in the goal detail's list that opens the stage targets. */
export function StageTargetsRow({
  goal,
  targets,
  onOpen,
}: {
  goal: Goal;
  targets: GoalFrameStageTargets;
  onOpen: () => void;
}) {
  const [today] = useState(todayKey);
  const line = useGoalLine(goal.id);
  const own = hasOwnStageTargets(goal, targets, line.data, today);
  return (
    <li>
      <button
        type="button"
        onClick={onOpen}
        className="flex min-h-tap w-full items-center gap-3 px-4 py-2 text-left active:bg-surface-3"
      >
        <span className="min-w-0 flex-1 truncate text-body">
          {own ? 'Etappenziele · selbst festgelegt' : 'Etappenziele selbst festlegen'}
        </span>
        <ChevronRightIcon aria-hidden className="shrink-0 text-text-subtle" />
      </button>
    </li>
  );
}

/**
 * Own stage targets: the frame's stages ending inside the goal's period with the line's value
 * on their last day – automatic, or an own value (the number wheel). The last stage ends with
 * the goal: its value is the target. Saved at once with "Rückgängig"; "Zurück auf automatisch"
 * removes all own values that can be changed now. Read only (with the frame's reason) while
 * they cannot be changed; stages that are over stay as they were.
 */
export function GoalStageTargetsSheet({
  goal,
  targets,
  open,
  onOpenChange,
}: {
  goal: Goal;
  targets: GoalFrameStageTargets;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const [today] = useState(todayKey);
  const line = useGoalLine(open ? goal.id : null);
  const from = targets.save ? targets.editableFrom : null;
  const saved = comingWaypoints(line.data, from);
  // The own values of the stages that can be changed (null: untouched, as saved).
  const [draft, setDraft] = useState<Map<string, number> | null>(null);
  const [expanded, setExpanded] = useState<string | null>(null);
  const [wasOpen, setWasOpen] = useState(false);
  if (open !== wasOpen) {
    setWasOpen(open);
    if (open) {
      setDraft(null);
      setExpanded(null);
    }
  }

  const stages = stageTargetStages(goal, targets.stages);
  const editableEnds = new Set(
    from === null ? [] : stages.filter((s) => s.endsOn >= from).map((s) => s.endsOn),
  );
  const own: Map<string, number> =
    draft ??
    new Map(saved.filter((w) => editableEnds.has(w.onDate)).map((w) => [w.onDate, w.value]));
  const points: GoalWaypoint[] = [...own].map(([onDate, value]) => ({ onDate, value }));
  const preview = line.data
    ? from === null
      ? line.data
      : applyWaypoints(line.data, points, from)
    : undefined;
  const knots = preview ? lineKnots(goal, preview) : null;
  const fixed = lineWaypoints(preview).filter((w) => !editableEnds.has(w.onDate));
  const rows = stageTargetRows(goal, { stages: targets.stages, editableFrom: from }, knots, [
    ...fixed,
    ...points,
  ]);
  const changed = draft !== null && !samePoints(points, savedOnStageEnds(saved, editableEnds));
  const final = targets.stages.find((s) => s.endsOn === goal.endsOn);
  // The line's end: the target valid at the goal's end.
  const finalValue = (knots ? lineValueAt(knots, goal.endsOn) : null) ?? goal.targetValue;
  const range = stageTargetRange(goal);
  const step = wheelStep(goal.metric, goal.unit, 'goal');
  const editable = from !== null;

  function setOwn(endsOn: string, value: number | null) {
    const next = new Map(own);
    if (value === null) next.delete(endsOn);
    else next.set(endsOn, value);
    setDraft(next);
  }

  function store(next: GoalWaypoint[], message: string) {
    const save = targets.save;
    if (!save) return;
    const previous = saved;
    onOpenChange(false);
    save(goal.id, next).catch(() => {
      showToast('Etappenziele konnten nicht gespeichert werden.');
    });
    showToast(message, {
      label: 'Rückgängig',
      onAction: () => {
        save(goal.id, previous).catch(() => {
          showToast('Rückgängig hat nicht geklappt.');
        });
      },
    });
  }

  return (
    <Sheet
      fullHeight
      open={open}
      onOpenChange={onOpenChange}
      title="Etappenziele"
      footer={
        editable ? (
          <div className="flex flex-col gap-2">
            <Button
              size="lg"
              fullWidth
              missing={changed ? null : 'Du hast nichts geändert.'}
              onClick={() => {
                store(points, 'Etappenziele gespeichert');
              }}
            >
              Speichern
            </Button>
            {saved.length > 0 && (
              <Button
                variant="ghost"
                fullWidth
                onClick={() => {
                  store([], 'Etappenziele wieder automatisch');
                }}
              >
                Zurück auf automatisch
              </Button>
            )}
          </div>
        ) : undefined
      }
    >
      <div className="flex flex-col gap-4">
        <p className="text-footnote text-text-muted">
          {editable
            ? 'Ohne eigene Werte teilt die App den Weg vom Start zum Ziel gleichmäßig auf. Tipp auf eine Etappe, um ihr Ziel selbst festzulegen.'
            : (targets.lockedNote ?? 'Gerade nicht änderbar.')}
        </p>
        {line.isPending ? (
          <div className="h-wheel" />
        ) : (
          <ul className="flex flex-col divide-y divide-border rounded-card bg-surface-2">
            {rows.map((row) => (
              <StageRow
                key={row.stage.endsOn}
                row={row}
                goal={goal}
                today={today}
                expanded={expanded === row.stage.endsOn}
                onToggle={() => {
                  setExpanded((e) => (e === row.stage.endsOn ? null : row.stage.endsOn));
                }}
              >
                {range && (
                  <div className="flex flex-col items-center gap-2 px-4 pb-3">
                    <GoalValueWheel
                      value={
                        row.own || row.value === null ? row.value : snapToStep(row.value, step)
                      }
                      suggested={!row.own}
                      step={step}
                      emptyStart={snapToStep(row.value ?? goal.startValue ?? 0, step)}
                      unit={goal.unit}
                      label={`${row.stage.label} ${unitCaption(goal.unit)}`}
                      min={range.min}
                      max={range.max}
                      onChange={(value) => {
                        setOwn(row.stage.endsOn, value);
                      }}
                    />
                    <p className="text-center text-footnote text-text-muted">
                      Zwischen Start ({formatGoalTarget(goal.startValue, goal)}) und Ziel (
                      {formatGoalTarget(goal.targetValue, goal)}).
                    </p>
                    {row.own && (
                      <Button
                        variant="ghost"
                        onClick={() => {
                          setOwn(row.stage.endsOn, null);
                        }}
                      >
                        Automatisch
                      </Button>
                    )}
                  </div>
                )}
              </StageRow>
            ))}
            <li className="flex min-h-tap items-center gap-3 px-4 py-2">
              <span className="flex min-w-0 flex-1 flex-col">
                <span className="truncate text-body">{final?.label ?? 'Ende'}</span>
                <span className="text-footnote text-text-subtle">Dein Ziel</span>
              </span>
              <span className="shrink-0 text-subhead text-text-muted tabular-nums">
                {formatGoalTarget(finalValue, goal)}
              </span>
            </li>
          </ul>
        )}
      </div>
    </Sheet>
  );
}

function StageRow({
  row,
  goal,
  today,
  expanded,
  onToggle,
  children,
}: {
  row: StageTargetRow;
  goal: Goal;
  today: string;
  expanded: boolean;
  onToggle: () => void;
  children: ReactNode;
}) {
  const over = row.stage.endsOn < today;
  // An ended stage shows its value only (a pin where the line stood is not "own").
  const state = over ? 'vorbei' : row.own ? 'selbst festgelegt' : 'automatisch';
  const content = (
    <>
      <span className="flex min-w-0 flex-1 flex-col">
        <span className="truncate text-body">{row.stage.label}</span>
        <span className={cn('text-footnote', row.own && !over ? 'text-text' : 'text-text-subtle')}>
          {state}
        </span>
      </span>
      <span
        className={cn(
          'shrink-0 text-subhead tabular-nums',
          row.own && !over ? 'font-semibold text-text' : 'text-text-muted',
        )}
      >
        {formatGoalTarget(row.value, goal)}
      </span>
    </>
  );
  if (!row.editable) {
    return <li className="flex min-h-tap items-center gap-3 px-4 py-2">{content}</li>;
  }
  return (
    <li>
      <button
        type="button"
        aria-expanded={expanded}
        onClick={onToggle}
        className="flex min-h-tap w-full items-center gap-3 px-4 py-2 text-left active:bg-surface-3"
      >
        {content}
      </button>
      {expanded && children}
    </li>
  );
}

function savedOnStageEnds(saved: readonly GoalWaypoint[], ends: ReadonlySet<string>) {
  return saved.filter((w) => ends.has(w.onDate));
}

function samePoints(a: readonly GoalWaypoint[], b: readonly GoalWaypoint[]): boolean {
  const key = (list: readonly GoalWaypoint[]) =>
    [...list]
      .sort((x, y) => (x.onDate < y.onDate ? -1 : 1))
      .map((p) => `${p.onDate}:${String(p.value)}`)
      .join('|');
  return key(a) === key(b);
}
