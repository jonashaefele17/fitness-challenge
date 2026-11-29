-- Goal editor: an exercise goal can be set before the exercise was ever trained.
--
-- Until now goal_reference_options('exercise_best') offered only exercises with a finished
-- set. On a fresh start (a new group right before its first season) nobody could set a
-- strength goal. Now the whole catalogue follows the trained exercises: one row per exercise
-- for all devices, last_used_on null, by name. A start value then has no suggestion and is
-- entered by hand.
--
-- Same signature and columns; habits and measurements are unchanged.
create or replace function public.goal_reference_options(p_metric text)
returns table (
  exercise_id uuid,
  device_id uuid,
  habit_id uuid,
  measurement_kind text,
  label text,
  detail text,
  unit text,
  needs_reps boolean,
  last_used_on date
)
language sql
stable
security definer
set search_path = ''
as $$
  with used as (
    select i.exercise_id, i.device_id, max(w.started_at) as last_at
      from public.workouts w
      join public.workout_items i on i.workout_id = w.id
     where w.user_id = (select auth.uid())
       and w.status = 'finished'
       and exists (select 1 from public.workout_sets s
                    where s.item_id = i.id and s.completed_at is not null and not s.is_warmup)
     group by i.exercise_id, i.device_id
  ),
  options as (
    select u.exercise_id, null::uuid as device_id, max(u.last_at) as last_at
      from used u group by u.exercise_id
    union all
    select u.exercise_id, u.device_id, u.last_at
      from used u
     where u.device_id is not null and not coalesce(private.device_comparable(u.device_id), true)
    union all
    -- Not trained yet: the rest of the catalogue (merged duplicates left out).
    select e.id, null::uuid, null::timestamptz
      from public.exercises e
     where e.merged_into is null
       and not exists (select 1 from used u where u.exercise_id = e.id)
  )
  select o.exercise_id, o.device_id, null::uuid, null::text, e.name,
         case when o.device_id is not null then concat_ws(' · ', dt.name, l.name) end,
         private.goal_unit('exercise_best', o.exercise_id, null),
         e.measure = 'weight_reps',
         o.last_at::date
    from options o
    join public.exercises e on e.id = o.exercise_id
    left join public.devices d on d.id = o.device_id
    left join public.device_types dt on dt.id = d.device_type_id
    left join public.locations l on l.id = d.location_id
   where p_metric = 'exercise_best'
  union all
  select null, null, h.id, null,
         (select v.name from public.habit_versions v where v.habit_id = h.id
           order by v.valid_from desc limit 1),
         null, 'percent', false,
         (select max(en.on_date) from public.habit_entries en where en.habit_id = h.id)
    from public.habits h
   where p_metric = 'habit_rate' and h.user_id = (select auth.uid()) and h.archived_at is null
  union all
  select null, null, null, k.key, k.label, null, k.unit, false,
         (select max(c.on_date) from public.body_measurements m
            join public.body_checkins c on c.id = m.checkin_id
           where c.user_id = (select auth.uid()) and m.kind = k.key and not c.skipped)
    from public.body_measurement_kinds k
   where p_metric = 'body_measurement'
  order by 9 desc nulls last, 5;
$$;
