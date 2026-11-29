import { useState } from 'react';
import { showToast } from '@/shared/lib';
import { Button, Sheet } from '@/shared/ui';
import { useGoalLine } from '../api/useGoals';
import { lineKnots, lineValueAt } from '../goal';
import { comingWaypoints, keptStageTargets, resetStagesText } from '../stageTargets';
import type { Goal, GoalFrameAdjust, GoalFrameStageTargets, UpdateGoalInput } from '../types';
import { GoalEditSheet } from './GoalEditSheet';

/**
 * A locked goal's adjustment (a frame's window): the goal editor for target and minimum. When
 * the target changes and the goal has own targets for coming stages, one question first:
 * "Neu aufteilen" or "Meine Etappenziele behalten" (the ones that no longer fit are named).
 * Saved at once with "Rückgängig" (the previous values and own targets again).
 */
export function GoalAdjustEditor({
  goal,
  adjust,
  stageTargets,
  open,
  onOpenChange,
}: {
  goal: Goal;
  adjust: GoalFrameAdjust;
  stageTargets: GoalFrameStageTargets | null;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const line = useGoalLine(goal.metricKind === 'level' ? goal.id : null);
  const [pending, setPending] = useState<UpdateGoalInput | null>(null);
  const from = stageTargets?.save ? stageTargets.editableFrom : null;
  const coming = comingWaypoints(line.data, from);

  function commit(input: UpdateGoalInput, keep: boolean) {
    const previous = goal;
    const before = coming;
    const knots = line.data ? lineKnots(goal, line.data) : null;
    const lineAtStart = knots && from ? lineValueAt(knots, from) : null;
    const targetChanged = input.targetValue !== goal.targetValue;
    const reset = !targetChanged
      ? []
      : keep
        ? keptStageTargets(before, lineAtStart, goal.startValue, input.targetValue).reset
        : before;
    adjust
      .save({
        goalId: goal.id,
        minValue: input.minValue,
        targetValue: input.targetValue,
        keepStageTargets: keep,
      })
      .catch(() => {
        showToast('Änderung konnte nicht gespeichert werden.');
      });
    const named = keep && stageTargets ? resetStagesText(reset, stageTargets.stages) : null;
    showToast(named ? `Ziel angepasst · ${named}` : 'Ziel angepasst', {
      label: 'Rückgängig',
      onAction: () => {
        const restore = stageTargets?.save;
        adjust
          .save({
            goalId: previous.id,
            minValue: previous.minValue,
            targetValue: previous.targetValue ?? input.targetValue,
            keepStageTargets: true,
          })
          .then(() => (reset.length > 0 && restore ? restore(previous.id, before) : undefined))
          .catch(() => {
            showToast('Rückgängig hat nicht geklappt.');
          });
      },
    });
  }

  return (
    <>
      <GoalEditSheet
        goal={goal}
        open={open}
        onOpenChange={onOpenChange}
        onSave={(input) => {
          onOpenChange(false);
          if (input.targetValue !== goal.targetValue && coming.length > 0) setPending(input);
          else commit(input, true);
        }}
        periodFixed
        title="Ziel anpassen"
        valuesNote={adjust.hint}
      />
      <Sheet
        open={pending !== null}
        onOpenChange={(next) => {
          if (!next) setPending(null);
        }}
        title="Deine Etappenziele"
      >
        <div className="flex flex-col gap-4 pt-1">
          <p className="text-subhead text-text-muted">
            Du hast für kommende Etappen eigene Ziele festgelegt. Wie geht es mit dem neuen Ziel
            weiter?
          </p>
          <div className="flex flex-col gap-2">
            <Button
              size="lg"
              fullWidth
              onClick={() => {
                if (pending) commit(pending, false);
                setPending(null);
              }}
            >
              Neu aufteilen
            </Button>
            <p className="px-1 text-footnote text-text-muted">
              Die kommenden Etappen gleichmäßig bis zum neuen Ziel.
            </p>
          </div>
          <div className="flex flex-col gap-2">
            <Button
              size="lg"
              variant="tinted"
              fullWidth
              onClick={() => {
                if (pending) commit(pending, true);
                setPending(null);
              }}
            >
              Meine Etappenziele behalten
            </Button>
            <p className="px-1 text-footnote text-text-muted">
              Was nicht mehr zwischen dem heutigen Stand und dem neuen Ziel liegt, wird automatisch
              gesetzt.
            </p>
          </div>
        </div>
      </Sheet>
    </>
  );
}
