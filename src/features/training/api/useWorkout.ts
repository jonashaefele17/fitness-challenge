import { useMutation, useQuery, useQueryClient, type QueryKey } from '@tanstack/react-query';
import type { QueryData } from '@supabase/supabase-js';
import { createContext, useContext } from 'react';
import { useUserId } from '@/features/auth';
import { showToast } from '@/shared/lib';
import { supabase } from '@/shared/lib/supabase';
import type {
  ActiveWorkout,
  Device,
  DurationEntryInput,
  ExerciseSummary,
  PreviousSet,
  TrendPoint,
  WorkoutItem,
  WorkoutSet,
} from '../types';
import { DEVICE_COLUMNS, toDevice } from './deviceRow';
import { trainingKeys } from './keys';

const ACTIVE_SELECT = `
  id, user_id, started_at, ended_at, duration_seconds, paused_at, paused_seconds, focus_id,
  template_id, plan_id, plan_on,
  training_types!inner(id, name, kind, icon, guided, catalog, focus_ids),
  locations(id, name, owner_id),
  workout_items(
    id, position, note, rep_min, rep_max, target_seconds, rest_seconds, per_side,
    side_rest_seconds, exercises!inner(id, name, measure, instructions),
    devices(${DEVICE_COLUMNS}),
    workout_sets(id, position, weight_kg, reps, duration_seconds, is_warmup, completed_at)
  )
`;

/**
 * All writes to the running workout share one queue, so they reach the server in order
 * (e.g. a new set never races ahead of the exercise it belongs to). The UI still updates
 * immediately (optimistic).
 */
const WORKOUT_SCOPE = { id: 'active-workout' } as const;
/** Marks the edits of the running workout, so others can tell whether some are still queued. */
export const workoutMutationKey = ['active-workout-edit'] as const;
/** Workouts (query keys) to re-read once no edit is queued any more. */
const resyncWhenIdle = new Map<string, QueryKey>();

const num = (value: number | string | null): number | null =>
  value === null ? null : Number(value);

const selectWorkout = () => supabase.from('workouts').select(ACTIVE_SELECT);
type WorkoutRow = QueryData<ReturnType<typeof selectWorkout>>[number];

function toActiveWorkout(data: WorkoutRow): ActiveWorkout {
  return {
    id: data.id,
    startedAt: data.started_at,
    endedAt: data.ended_at,
    durationSeconds: data.duration_seconds,
    pausedAt: data.paused_at,
    pausedSeconds: data.paused_seconds,
    focusId: data.focus_id,
    templateId: data.template_id,
    plan: data.plan_id && data.plan_on ? { id: data.plan_id, onDate: data.plan_on } : null,
    location: data.locations
      ? {
          id: data.locations.id,
          name: data.locations.name,
          private: data.locations.owner_id === data.user_id,
        }
      : null,
    trainingType: {
      id: data.training_types.id,
      name: data.training_types.name,
      icon: data.training_types.icon,
      kind: data.training_types.kind === 'duration' ? 'duration' : 'exercises',
      guided: data.training_types.guided,
      catalog: data.training_types.catalog === 'mobility' ? 'mobility' : 'strength',
      focusIds: data.training_types.focus_ids,
    },
    items: data.workout_items
      .map((item): WorkoutItem => ({
        id: item.id,
        position: item.position,
        note: item.note,
        repMin: item.rep_min,
        repMax: item.rep_max,
        targetSeconds: item.target_seconds,
        restSeconds: item.rest_seconds,
        perSide: item.per_side,
        sideRestSeconds: item.side_rest_seconds,
        device: item.devices ? toDevice(item.devices) : null,
        exercise: {
          id: item.exercises.id,
          name: item.exercises.name,
          measure: item.exercises.measure,
          instructions: item.exercises.instructions,
        },
        sets: item.workout_sets
          .map((set): WorkoutSet => ({
            id: set.id,
            position: set.position,
            weightKg: num(set.weight_kg),
            reps: set.reps,
            durationSeconds: set.duration_seconds,
            isWarmup: set.is_warmup,
            completedAt: set.completed_at,
          }))
          .sort((a, b) => a.position - b.position),
      }))
      .sort((a, b) => a.position - b.position),
  };
}

/**
 * Which cached workout the workout screen edits: the running one (default) or a finished
 * one opened for editing. All optimistic writes go to this cache entry.
 */
export const WorkoutCacheContext = createContext<QueryKey | null>(null);

/** Editing an older workout: "Vorher" means before its start (null: the latest). */
export const PreviousBeforeContext = createContext<string | null>(null);

/** My running workout with exercises and sets, or null. */
export function useActiveWorkout() {
  const userId = useUserId();
  return useQuery({
    queryKey: trainingKeys.active(userId),
    queryFn: async (): Promise<ActiveWorkout | null> => {
      const { data, error } = await selectWorkout()
        .eq('user_id', userId)
        .eq('status', 'active')
        .maybeSingle();
      if (error) throw error;
      if (!data) return null;
      return toActiveWorkout(data);
    },
  });
}

/** Optimistic edits of the cached running workout with rollback on error. */
function useActiveMutation<TInput>(
  mutationFn: (input: TInput) => Promise<unknown>,
  apply: (workout: ActiveWorkout, input: TInput) => ActiveWorkout,
  { refetch = false }: { refetch?: boolean } = {},
) {
  const queryClient = useQueryClient();
  const activeKey = trainingKeys.active(useUserId());
  const key = useContext(WorkoutCacheContext) ?? activeKey;
  return useMutation({
    mutationFn,
    mutationKey: workoutMutationKey,
    scope: WORKOUT_SCOPE,
    onMutate: async (input: TInput) => {
      await queryClient.cancelQueries({ queryKey: key });
      const previous = queryClient.getQueryData<ActiveWorkout | null>(key);
      if (previous) queryClient.setQueryData(key, apply(previous, input));
      return { previous };
    },
    onError: (error, _input, context) => {
      queryClient.setQueryData(key, context?.previous);
      // Never fail silently: tell the user and resync with the server.
      console.error('Saving the workout failed', error);
      showToast('Konnte nicht gespeichert werden – bitte nochmal.');
    },
    onSettled: (_data, error) => {
      // Edits are written one after the other. Re-reading while some are still queued would
      // show the workout without them (ticked sets jump back), so a resync – after an error
      // (the rollback above may have taken later edits with it) or when the edit asks for
      // it – waits for the last one of the burst.
      if (refetch || error) resyncWhenIdle.set(JSON.stringify(key), key);
      if (queryClient.isMutating({ mutationKey: workoutMutationKey }) > 1) return;
      const keys = [...resyncWhenIdle.values()];
      resyncWhenIdle.clear();
      for (const queryKey of keys) void queryClient.invalidateQueries({ queryKey });
    },
  });
}

const mapItem = (
  workout: ActiveWorkout,
  itemId: string,
  fn: (item: WorkoutItem) => WorkoutItem,
): ActiveWorkout => ({
  ...workout,
  items: workout.items.map((item) => (item.id === itemId ? fn(item) : item)),
});

// ---------------------------------------------------------------------------
// Start, finish, discard, pause
// ---------------------------------------------------------------------------
export function useStartWorkout() {
  const queryClient = useQueryClient();
  const userId = useUserId();
  return useMutation({
    mutationFn: async ({
      trainingTypeId,
      templateId,
      plan,
    }: {
      trainingTypeId: string;
      /** Start with a template (mine or a group mate's). */
      templateId?: string | undefined;
      /** Started from a plan: that date counts as done once finished. */
      plan?: { id: string; onDate: string } | undefined;
    }) => {
      const { error } = await supabase.rpc('start_workout', {
        p_training_type_id: trainingTypeId,
        ...(templateId && { p_template_id: templateId }),
        ...(plan && { p_plan_id: plan.id, p_plan_on: plan.onDate }),
      });
      if (error) throw error;
    },
    onSuccess: () => queryClient.invalidateQueries({ queryKey: trainingKeys.active(userId) }),
  });
}

/** Light entry: one tap "Training erledigt" with duration (± distance, intensity, note). */
export function useLogDurationEntry() {
  const queryClient = useQueryClient();
  const userId = useUserId();
  return useMutation({
    mutationFn: async (input: DurationEntryInput) => {
      const { data, error } = await supabase.rpc('start_workout', {
        p_training_type_id: input.trainingTypeId,
      });
      if (error) throw error;
      try {
        const { error: updateError } = await supabase
          .from('workouts')
          .update({
            duration_seconds: Math.round(input.durationMinutes * 60),
            distance_m: input.distanceKm !== undefined ? Math.round(input.distanceKm * 1000) : null,
            intensity: input.intensity ?? null,
            note: input.note?.trim() ? input.note.trim() : null,
            variant: input.variant ?? null,
          })
          .eq('id', data.id);
        if (updateError) throw updateError;
        const { error: finishError } = await supabase.rpc('finish_workout', {
          p_workout_id: data.id,
        });
        if (finishError) throw finishError;
      } catch (error) {
        // Never leave a running workout behind: it would block every further start.
        await supabase.from('workouts').delete().eq('id', data.id).eq('status', 'active');
        throw error;
      }
    },
    onSettled: () => queryClient.invalidateQueries({ queryKey: trainingKeys.all(userId) }),
  });
}

export interface FinishedWorkout {
  id: string;
  startedAt: string;
  endedAt: string;
  pausedSeconds: number;
}

export function useFinishWorkout() {
  const queryClient = useQueryClient();
  const userId = useUserId();
  return useMutation({
    scope: WORKOUT_SCOPE,
    mutationFn: async (workoutId: string): Promise<FinishedWorkout> => {
      const { data, error } = await supabase.rpc('finish_workout', { p_workout_id: workoutId });
      if (error) throw error;
      return {
        id: data.id,
        startedAt: data.started_at,
        endedAt: data.ended_at ?? data.started_at,
        pausedSeconds: data.paused_seconds,
      };
    },
    onSuccess: () => {
      queryClient.setQueryData(trainingKeys.active(userId), null);
      void queryClient.invalidateQueries({ queryKey: trainingKeys.all(userId) });
    },
    onError: (error) => {
      console.error('Finishing the workout failed', error);
      showToast('Training konnte nicht beendet werden – bitte nochmal.');
    },
  });
}

export function useDiscardWorkout() {
  const queryClient = useQueryClient();
  const userId = useUserId();
  return useMutation({
    scope: WORKOUT_SCOPE,
    mutationFn: async (workoutId: string) => {
      const { error } = await supabase.from('workouts').delete().eq('id', workoutId);
      if (error) throw error;
    },
    onSuccess: () => {
      queryClient.setQueryData(trainingKeys.active(userId), null);
    },
    onError: (error) => {
      console.error('Discarding the workout failed', error);
      showToast('Training konnte nicht verworfen werden – bitte nochmal.');
    },
  });
}

export function useTogglePause() {
  return useActiveMutation(
    async (workout: ActiveWorkout) => {
      const now = new Date();
      const changes = workout.pausedAt
        ? {
            paused_at: null,
            paused_seconds:
              workout.pausedSeconds +
              Math.round((now.getTime() - new Date(workout.pausedAt).getTime()) / 1000),
          }
        : { paused_at: now.toISOString() };
      const { error } = await supabase.from('workouts').update(changes).eq('id', workout.id);
      if (error) throw error;
    },
    (workout) =>
      workout.pausedAt
        ? {
            ...workout,
            pausedAt: null,
            pausedSeconds:
              workout.pausedSeconds +
              Math.round((Date.now() - new Date(workout.pausedAt).getTime()) / 1000),
          }
        : { ...workout, pausedAt: new Date().toISOString() },
  );
}

// ---------------------------------------------------------------------------
// Exercises in the workout
// ---------------------------------------------------------------------------
/** The order of the exercises, saved at once. */
async function savePositions(workoutId: string, items: WorkoutItem[]) {
  const { error } = await supabase.rpc('set_item_positions', {
    p_workout_id: workoutId,
    p_item_ids: items.map((item) => item.id),
  });
  if (error) throw error;
}

/** Inserts an exercise right after the given item (or at the end) with one empty set. */
export function useAddExercise(workoutId: string) {
  return useActiveMutation(
    async ({
      itemId,
      setId,
      exercise,
      device,
      afterItemId,
      items,
      beforeInsert,
    }: {
      itemId: string;
      setId: string;
      exercise: ExerciseSummary;
      device: Device | null;
      afterItemId: string | null;
      items: WorkoutItem[];
      /** Runs before the exercise is saved (e.g. keep it out of a shared list). */
      beforeInsert?: (() => Promise<void>) | undefined;
    }) => {
      await beforeInsert?.();
      const index = afterItemId
        ? items.findIndex((item) => item.id === afterItemId) + 1
        : items.length;
      const { error } = await supabase.from('workout_items').insert({
        id: itemId,
        workout_id: workoutId,
        exercise_id: exercise.id,
        device_id: device?.id ?? null,
        position: index,
      });
      if (error) throw error;
      const { error: setError } = await supabase
        .from('workout_sets')
        .insert({ id: setId, item_id: itemId, position: 0 });
      if (setError) throw setError;
      const reordered = [...items];
      reordered.splice(index, 0, { id: itemId } as WorkoutItem);
      await savePositions(workoutId, reordered);
    },
    (workout, { itemId, setId, exercise, device, afterItemId }) => {
      const index = afterItemId
        ? workout.items.findIndex((item) => item.id === afterItemId) + 1
        : workout.items.length;
      const items = [...workout.items];
      items.splice(index, 0, {
        id: itemId,
        position: index,
        note: null,
        repMin: null,
        repMax: null,
        targetSeconds: null,
        restSeconds: 0,
        perSide: false,
        sideRestSeconds: 0,
        device,
        exercise,
        sets: [
          {
            id: setId,
            position: 0,
            weightKg: null,
            reps: null,
            durationSeconds: null,
            isWarmup: false,
            completedAt: null,
          },
        ],
      });
      return { ...workout, items: items.map((item, position) => ({ ...item, position })) };
    },
  );
}

export function useReorderItems(workoutId: string) {
  return useActiveMutation(
    async (items: WorkoutItem[]) => savePositions(workoutId, items),
    (workout, items) => ({
      ...workout,
      items: items.map((item, position) => ({ ...item, position })),
    }),
  );
}

export function useRemoveItem() {
  return useActiveMutation(
    async (itemId: string) => {
      const { error } = await supabase.from('workout_items').delete().eq('id', itemId);
      if (error) throw error;
    },
    (workout, itemId) => ({
      ...workout,
      items: workout.items.filter((item) => item.id !== itemId),
    }),
  );
}

export function useSwapExercise() {
  return useActiveMutation(
    async ({ itemId, exercise }: { itemId: string; exercise: ExerciseSummary }) => {
      const { error } = await supabase
        .from('workout_items')
        .update({ exercise_id: exercise.id })
        .eq('id', itemId);
      if (error) throw error;
    },
    (workout, { itemId, exercise }) => mapItem(workout, itemId, (item) => ({ ...item, exercise })),
  );
}

export function useUpdateItemNote() {
  return useActiveMutation(
    async ({ itemId, note }: { itemId: string; note: string }) => {
      const { error } = await supabase
        .from('workout_items')
        .update({ note: note.trim() || null })
        .eq('id', itemId);
      if (error) throw error;
    },
    (workout, { itemId, note }) =>
      mapItem(workout, itemId, (item) => ({ ...item, note: note.trim() || null })),
  );
}

// ---------------------------------------------------------------------------
// Sets (each change is saved immediately)
// ---------------------------------------------------------------------------
export function useAddSet() {
  return useActiveMutation(
    async ({ itemId, set }: { itemId: string; set: WorkoutSet }) => {
      const { error } = await supabase.from('workout_sets').insert({
        id: set.id,
        item_id: itemId,
        position: set.position,
        weight_kg: set.weightKg,
        reps: set.reps,
        duration_seconds: set.durationSeconds,
        is_warmup: set.isWarmup,
        completed_at: set.completedAt,
      });
      if (error) throw error;
    },
    (workout, { itemId, set }) =>
      mapItem(workout, itemId, (item) => ({
        ...item,
        sets: [...item.sets, set].sort((a, b) => a.position - b.position),
      })),
  );
}

export type SetChanges = Partial<
  Pick<WorkoutSet, 'weightKg' | 'reps' | 'durationSeconds' | 'isWarmup' | 'completedAt'>
>;

export function useUpdateSet() {
  return useActiveMutation(
    async ({ setId, changes }: { itemId: string; setId: string; changes: SetChanges }) => {
      const { error } = await supabase
        .from('workout_sets')
        .update({
          ...(changes.weightKg !== undefined && { weight_kg: changes.weightKg }),
          ...(changes.reps !== undefined && { reps: changes.reps }),
          ...(changes.durationSeconds !== undefined && {
            duration_seconds: changes.durationSeconds,
          }),
          ...(changes.isWarmup !== undefined && { is_warmup: changes.isWarmup }),
          ...(changes.completedAt !== undefined && { completed_at: changes.completedAt }),
        })
        .eq('id', setId);
      if (error) throw error;
    },
    (workout, { itemId, setId, changes }) =>
      mapItem(workout, itemId, (item) => ({
        ...item,
        sets: item.sets.map((set) => (set.id === setId ? { ...set, ...changes } : set)),
      })),
  );
}

export function useDeleteSet() {
  return useActiveMutation(
    async ({ setId }: { itemId: string; setId: string }) => {
      const { error } = await supabase.from('workout_sets').delete().eq('id', setId);
      if (error) throw error;
    },
    (workout, { itemId, setId }) =>
      mapItem(workout, itemId, (item) => ({
        ...item,
        sets: item.sets.filter((set) => set.id !== setId),
      })),
  );
}

// ---------------------------------------------------------------------------
// History
// ---------------------------------------------------------------------------
export function usePreviousSets(exerciseId: string, deviceId: string | null) {
  const userId = useUserId();
  const before = useContext(PreviousBeforeContext);
  return useQuery({
    queryKey: [...trainingKeys.previous(userId, exerciseId), deviceId, before],
    staleTime: 10 * 60_000,
    queryFn: async (): Promise<PreviousSet[]> => {
      const { data, error } = await supabase.rpc('previous_sets', {
        p_exercise_id: exerciseId,
        ...(deviceId && { p_device_id: deviceId }),
        ...(before && { p_before: before }),
      });
      if (error) throw error;
      return data.map((row) => ({
        position: row.set_position,
        weightKg: num(row.weight_kg),
        reps: row.reps,
        durationSeconds: row.duration_seconds,
        isWarmup: row.is_warmup,
        sameDevice: row.same_device,
      }));
    },
  });
}

export function useExerciseTrend(exerciseId: string, deviceId: string | null) {
  const userId = useUserId();
  return useQuery({
    queryKey: [...trainingKeys.trend(userId, exerciseId), deviceId],
    staleTime: 10 * 60_000,
    queryFn: async (): Promise<TrendPoint[]> => {
      const { data, error } = await supabase.rpc('exercise_trend', {
        p_exercise_id: exerciseId,
        p_limit: 6,
        ...(deviceId && { p_device_id: deviceId }),
      });
      if (error) throw error;
      return data.map((row) => ({ startedAt: row.workout_started_at, value: row.value }));
    },
  });
}

/** Undo for removing an exercise: puts the item and its sets back where they were. */
export function useRestoreItem(workoutId: string) {
  return useActiveMutation(
    async ({ item, items }: { item: WorkoutItem; items: WorkoutItem[] }) => {
      const { error } = await supabase.from('workout_items').insert({
        id: item.id,
        workout_id: workoutId,
        exercise_id: item.exercise.id,
        device_id: item.device?.id ?? null,
        position: item.position,
        note: item.note,
      });
      if (error) throw error;
      if (item.sets.length > 0) {
        const { error: setError } = await supabase.from('workout_sets').insert(
          item.sets.map((set) => ({
            id: set.id,
            item_id: item.id,
            position: set.position,
            weight_kg: set.weightKg,
            reps: set.reps,
            duration_seconds: set.durationSeconds,
            is_warmup: set.isWarmup,
            completed_at: set.completedAt,
          })),
        );
        if (setError) throw setError;
      }
      const restored = [...items.filter((other) => other.id !== item.id)];
      restored.splice(item.position, 0, item);
      await savePositions(workoutId, restored);
    },
    (workout, { item }) => {
      const items = workout.items.filter((other) => other.id !== item.id);
      items.splice(item.position, 0, item);
      return { ...workout, items: items.map((other, position) => ({ ...other, position })) };
    },
  );
}

/** Change where the running workout happens (null: on the road). */
export function useSetWorkoutLocation(workoutId: string) {
  return useActiveMutation(
    async (place: ActiveWorkout['location']) => {
      const { error } = await supabase
        .from('workouts')
        .update({ location_id: place?.id ?? null })
        .eq('id', workoutId);
      if (error) throw error;
    },
    (workout, place) => ({ ...workout, location: place }),
  );
}

/** Choose (or clear) the device for an exercise in the running workout. */
export function useSetItemDevice() {
  return useActiveMutation(
    async ({ itemId, device }: { itemId: string; device: Device | null }) => {
      const { error } = await supabase
        .from('workout_items')
        .update({ device_id: device?.id ?? null })
        .eq('id', itemId);
      if (error) throw error;
    },
    (workout, { itemId, device }) => mapItem(workout, itemId, (item) => ({ ...item, device })),
  );
}

/** Set (or clear) the training focus, e.g. Push; it filters the exercise picker. */
export function useSetWorkoutFocus(workoutId: string) {
  return useActiveMutation(
    async (focusId: string | null) => {
      const { error } = await supabase
        .from('workouts')
        .update({ focus_id: focusId })
        .eq('id', workoutId);
      if (error) throw error;
    },
    (workout, focusId) => ({ ...workout, focusId }),
  );
}

export interface Progression {
  repMin: number | null;
  repMax: number | null;
  /** Heaviest working weight last time and the most reps done with it. */
  lastWeightKg: number | null;
  lastReps: number | null;
  stepKg: number;
  suggestedWeightKg: number | null;
  /** Top of the rep range reached last time: one weight step up. */
  goUp: boolean;
}

/** Double progression suggestion for an exercise (computed on the server). */
export function useProgression(
  exerciseId: string,
  deviceId: string | null,
  repMin: number | null,
  repMax: number | null,
) {
  const userId = useUserId();
  return useQuery({
    queryKey: [...trainingKeys.all(userId), 'progression', exerciseId, deviceId, repMin, repMax],
    staleTime: 10 * 60_000,
    queryFn: async (): Promise<Progression | null> => {
      const { data, error } = await supabase.rpc('exercise_progression', {
        p_exercise_id: exerciseId,
        ...(deviceId && { p_device_id: deviceId }),
        ...(repMin !== null && { p_rep_min: repMin }),
        ...(repMax !== null && { p_rep_max: repMax }),
      });
      if (error) throw error;
      const row = data[0];
      if (!row) return null;
      const num = (value: unknown) => (value === null ? null : Number(value));
      return {
        repMin: row.rep_min,
        repMax: row.rep_max,
        lastWeightKg: num(row.last_weight_kg),
        lastReps: row.last_reps,
        stepKg: row.step_kg,
        suggestedWeightKg: num(row.suggested_weight_kg),
        goUp: row.go_up,
      };
    },
  });
}

export interface WorkoutRecord {
  exerciseId: string;
  weightKg: number | null;
  reps: number | null;
  durationSeconds: number | null;
  previousWeightKg: number | null;
  previousReps: number | null;
  previousDurationSeconds: number | null;
}

/** New bests of a finished workout of mine (computed on the server). */
export function useWorkoutRecords(workoutId: string | null) {
  const userId = useUserId();
  return useQuery({
    queryKey: [...trainingKeys.all(userId), 'workout-records', workoutId],
    enabled: workoutId !== null,
    queryFn: async (): Promise<WorkoutRecord[]> => {
      if (!workoutId) return [];
      const { data, error } = await supabase.rpc('workout_records', { p_workout_id: workoutId });
      if (error) throw error;
      const num = (value: unknown) => (value === null ? null : Number(value));
      return data.map((row) => ({
        exerciseId: row.exercise_id,
        weightKg: num(row.weight_kg),
        reps: row.reps,
        durationSeconds: row.duration_seconds,
        previousWeightKg: num(row.previous_weight_kg),
        previousReps: row.previous_reps,
        previousDurationSeconds: row.previous_duration_seconds,
      }));
    },
  });
}

// ---------------------------------------------------------------------------
// Edit finished workouts, add workouts afterwards
// ---------------------------------------------------------------------------

export const editKey = (userId: string, workoutId: string) =>
  [...trainingKeys.all(userId), 'edit', workoutId] as const;

/** One of my finished workouts, loaded for the workout screen in edit mode. */
export function useEditableWorkout(workoutId: string) {
  const userId = useUserId();
  return useQuery({
    queryKey: editKey(userId, workoutId),
    queryFn: async (): Promise<ActiveWorkout | null> => {
      const { data, error } = await selectWorkout()
        .eq('id', workoutId)
        .eq('user_id', userId)
        .eq('status', 'finished')
        .maybeSingle();
      if (error) throw error;
      return data ? toActiveWorkout(data) : null;
    },
  });
}

export interface LogPastWorkoutInput {
  trainingTypeId: string;
  startedAt: Date;
  durationMinutes: number;
  templateId?: string | undefined;
  distanceKm?: number | undefined;
  intensity?: number | undefined;
  note?: string | undefined;
  variant?: string | undefined;
}

/** Adds a finished workout afterwards; returns its id (exercise workouts open for editing). */
export function useLogPastWorkout() {
  const queryClient = useQueryClient();
  const userId = useUserId();
  return useMutation({
    mutationFn: async (input: LogPastWorkoutInput): Promise<string> => {
      const { data, error } = await supabase.rpc('log_past_workout', {
        p_training_type_id: input.trainingTypeId,
        p_started_at: input.startedAt.toISOString(),
        p_duration_seconds: Math.round(input.durationMinutes * 60),
        ...(input.templateId && { p_template_id: input.templateId }),
        ...(input.distanceKm !== undefined && {
          p_distance_m: Math.round(input.distanceKm * 1000),
        }),
        ...(input.intensity !== undefined && { p_intensity: input.intensity }),
        ...(input.note?.trim() && { p_note: input.note.trim() }),
        ...(input.variant && { p_variant: input.variant }),
      });
      if (error) throw error;
      return data;
    },
    onSettled: () => queryClient.invalidateQueries({ queryKey: trainingKeys.all(userId) }),
  });
}

/** Moves a finished workout of mine and/or changes its duration. */
export function useUpdateWorkoutTime(workoutId: string) {
  const queryClient = useQueryClient();
  const userId = useUserId();
  return useMutation({
    mutationFn: async (input: { startedAt: Date; durationMinutes: number }) => {
      const { error } = await supabase.rpc('update_workout_time', {
        p_workout_id: workoutId,
        p_started_at: input.startedAt.toISOString(),
        p_duration_seconds: Math.round(input.durationMinutes * 60),
      });
      if (error) throw error;
    },
    onSettled: () => queryClient.invalidateQueries({ queryKey: trainingKeys.all(userId) }),
  });
}

/** Deletes a finished workout of mine (with everything in it). */
export function useDeleteWorkout() {
  const queryClient = useQueryClient();
  const userId = useUserId();
  return useMutation({
    mutationFn: async (workoutId: string) => {
      const { error } = await supabase.from('workouts').delete().eq('id', workoutId);
      if (error) throw error;
    },
    onSettled: () => queryClient.invalidateQueries({ queryKey: trainingKeys.all(userId) }),
  });
}

/** The stored form of a workout for restore_workout (its state when editing began). */
function toSnapshot(workout: ActiveWorkout) {
  return {
    startedAt: workout.startedAt,
    endedAt: workout.endedAt,
    durationSeconds: workout.durationSeconds,
    pausedSeconds: workout.pausedSeconds,
    locationId: workout.location?.id ?? null,
    focusId: workout.focusId,
    items: workout.items.map((item) => ({
      id: item.id,
      exerciseId: item.exercise.id,
      deviceId: item.device?.id ?? null,
      position: item.position,
      note: item.note,
      repMin: item.repMin,
      repMax: item.repMax,
      targetSeconds: item.targetSeconds,
      restSeconds: item.restSeconds,
      perSide: item.perSide,
      sideRestSeconds: item.sideRestSeconds,
      sets: item.sets.map((set) => ({
        id: set.id,
        position: set.position,
        weightKg: set.weightKg,
        reps: set.reps,
        durationSeconds: set.durationSeconds,
        isWarmup: set.isWarmup,
        completedAt: set.completedAt,
      })),
    })),
  };
}

/** Whether a workout differs from its snapshot (anything a restore would change). */
export function workoutChanged(snapshot: ActiveWorkout, current: ActiveWorkout): boolean {
  return JSON.stringify(toSnapshot(snapshot)) !== JSON.stringify(toSnapshot(current));
}

/** "Änderungen verwerfen": back to the state when editing began (ids kept). */
export function useRestoreWorkout() {
  const queryClient = useQueryClient();
  const userId = useUserId();
  return useMutation({
    scope: WORKOUT_SCOPE,
    mutationFn: async (snapshot: ActiveWorkout) => {
      const { error } = await supabase.rpc('restore_workout', {
        p_workout_id: snapshot.id,
        p_snapshot: toSnapshot(snapshot),
      });
      if (error) throw error;
    },
    onSettled: () => queryClient.invalidateQueries({ queryKey: trainingKeys.all(userId) }),
  });
}
