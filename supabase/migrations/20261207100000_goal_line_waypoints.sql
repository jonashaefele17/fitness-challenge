-- Baustein 8e-1 (goals, personal): the goal line of a level goal as straight pieces between
-- waypoints, with a kink where the target changes. Personal only: nothing here references
-- seasons or any social table (rule 13); a season reads this line through its functions.
--
--   goal_waypoints: "on this day the line is at this value" (level goals only). Written only
--                   through set_goal_waypoints, which asks private.can_edit_goal.
--
-- The line (private.goal_line_knots / private.goal_line_value), for level goals with a start
-- value – rates have no line:
--   1. Knots in date order: (start day, start value), every waypoint dated strictly inside
--      the period (others are ignored, e.g. after the period changed), and (end day, the
--      target of the version valid on the start day). Between two knots the line is
--      straight; before the start it is the start value, after the end the end value.
--   2. Then every later version (valid_from after the start, at most the end day), in date
--      order: its day D gets an implicit knot carrying the value the line built so far has
--      on D (no knot when D already is one – a waypoint lies on that line anyway), and the
--      end knot takes the new target. So up to D the line is the one that was valid before
--      (towards the old target), from D it runs on from where that line stood to the new
--      target (through the waypoints after D) – no jump at D. A change on the end day itself
--      only moves the end value. Versions after the end do not bend the line (as goal_figures
--      never reads them).
--   Waypoints dated before D stay where they are; those after D lie on the new piece as
--   given (8e-3 decides which of them to keep when a target changes).
-- Worked example: 85 → 80 kg over 1.12.–31.12. (30 days), a waypoint 83 kg on 11.12., the
-- target changed to 78 kg from 21.12.: knots 1.12. 85 · 11.12. 83 · 31.12. 80 give 81.5 on
-- 21.12.; with the change: 1.12. 85 · 11.12. 83 · 21.12. 81.5 · 31.12. 78 – on 26.12. 79.75.
--
-- This replaces the straight line start → (target valid that day), which jumped on the day
-- of a change, for every level goal (also private ones without a season). goal_figures
-- (expected_value, on_track) and goal_history (expected_value per point) now read this one
-- line; everything else in them is unchanged. goal_line returns the knots for a chart and
-- for values at other days (a stage's end), masked as goal_progress masks expected_value.

-- ---------------------------------------------------------------------------
-- Waypoints
-- ---------------------------------------------------------------------------
create table public.goal_waypoints (
  goal_id uuid not null references public.goals (id) on delete cascade,
  on_date date not null,
  value numeric(8, 2) not null,
  created_at timestamptz not null default now(),
  primary key (goal_id, on_date)
);

alter table public.goal_waypoints enable row level security;
revoke all on public.goal_waypoints from anon, authenticated;
-- Reading: the owner only (others get the line masked through goal_line). Writing only
-- through set_goal_waypoints.
grant select on public.goal_waypoints to authenticated;
create policy "goal_waypoints: own goal" on public.goal_waypoints
  for select to authenticated
  using (exists (select 1 from public.goals g
                  where g.id = goal_id and g.user_id = (select auth.uid())));

-- ---------------------------------------------------------------------------
-- The line
-- ---------------------------------------------------------------------------

-- The value of a line through knots (dates ascending, distinct) on a day: straight between
-- two knots, the first value before the first knot, the last after the last. null without
-- knots.
create function private.line_value_at(p_dates date[], p_values numeric[], p_on date)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
declare
  n integer := coalesce(array_length(p_dates, 1), 0);
  i integer;
begin
  if n = 0 or p_on is null then
    return null;
  end if;
  if p_on <= p_dates[1] then
    return p_values[1];
  end if;
  if p_on >= p_dates[n] then
    return p_values[n];
  end if;
  for i in 2 .. n loop
    if p_on <= p_dates[i] then
      return p_values[i - 1] + (p_values[i] - p_values[i - 1])
             * (p_on - p_dates[i - 1])::numeric / (p_dates[i] - p_dates[i - 1]);
    end if;
  end loop;
  return p_values[n];
end;
$$;

-- The knots of a goal's line (see the header), in date order, values not rounded. Nothing
-- for rates, without a start value or without a version. No access check: callers check.
create function private.goal_line_knots(p_goal public.goals)
returns table (
  on_date date,
  value numeric
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  g public.goals := p_goal;
  v_base public.goal_versions;
  v_dates date[];
  v_vals numeric[];
  v_version record;
  v_at numeric;
  v_pos integer;
begin
  if g.id is null or g.start_value is null
     or not exists (select 1 from public.goal_metrics m where m.key = g.metric and m.kind = 'level') then
    return;
  end if;
  v_base := private.goal_version_at(g.id, g.starts_on);
  if v_base.goal_id is null then
    return;
  end if;

  select array[g.starts_on] || coalesce(array_agg(w.on_date order by w.on_date), '{}'::date[])
           || array[g.ends_on],
         array[g.start_value::numeric]
           || coalesce(array_agg(w.value::numeric order by w.on_date), '{}'::numeric[])
           || array[v_base.target_value::numeric]
    into v_dates, v_vals
    from public.goal_waypoints w
   where w.goal_id = g.id and w.on_date > g.starts_on and w.on_date < g.ends_on;

  for v_version in
    select v.valid_from, v.target_value
      from public.goal_versions v
     where v.goal_id = g.id
       and v.valid_from > g.starts_on
       and v.valid_from <= g.ends_on
       and v.valid_from <> v_base.valid_from
     order by v.valid_from
  loop
    if v_version.valid_from < g.ends_on and not (v_version.valid_from = any (v_dates)) then
      v_at := private.line_value_at(v_dates, v_vals, v_version.valid_from);
      select count(*)::integer into v_pos from unnest(v_dates) d where d < v_version.valid_from;
      v_dates := v_dates[1:v_pos] || v_version.valid_from || v_dates[v_pos + 1:];
      v_vals := v_vals[1:v_pos] || v_at || v_vals[v_pos + 1:];
    end if;
    v_vals[array_length(v_vals, 1)] := v_version.target_value;
  end loop;

  return query
    select u.d, u.v from unnest(v_dates, v_vals) u (d, v) order by u.d;
end;
$$;

-- The one place for "where is the line on this day" (2 decimals; null for rates). No access
-- check: callers check and mask.
create function private.goal_line_value(p_goal public.goals, p_on date)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select round(private.line_value_at(array_agg(k.on_date order by k.on_date),
                                     array_agg(k.value order by k.on_date), p_on), 2)
    from private.goal_line_knots(p_goal) k;
$$;

-- ---------------------------------------------------------------------------
-- The figures read the line (otherwise unchanged; latest definition:
-- 20261130100300_training_goal_week_cap.sql)
-- ---------------------------------------------------------------------------
create or replace function private.goal_figures(p_goal public.goals, p_today date, p_time_zone text)
returns table (
  evaluated_on date,
  phase text,
  min_value numeric,
  target_value numeric,
  current_value numeric,
  current_on date,
  expected_value numeric,
  progress_pct numeric,
  status text,
  on_track boolean,
  counted integer,
  min_met integer,
  target_met integer,
  count_unit text,
  week_done integer,
  week_min integer,
  week_target integer,
  best_weight_kg numeric,
  best_reps integer,
  best_duration_seconds integer
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  g public.goals := p_goal;
  v_eval date := least(p_today, p_goal.ends_on);
  v_phase text := case when p_today < p_goal.starts_on then 'upcoming'
                       when p_today > p_goal.ends_on then 'ended'
                       else 'running' end;
  v_version public.goal_versions;
  v_min numeric;
  v_target numeric;
  v_cur numeric;
  v_cur_on date;
  v_expected numeric;
  v_progress numeric;
  v_status text;
  v_on_track boolean;
  v_counted integer;
  v_min_met integer;
  v_target_met integer;
  v_unit text;
  v_week_done integer;
  v_week_min integer;
  v_week_target integer;
  v_best_kg numeric;
  v_best_reps integer;
  v_best_seconds integer;
  v_dir numeric;
  v_done_total integer;
  v_min_total integer;
  v_target_total integer;
begin
  v_version := private.goal_version_at(g.id, v_eval);
  v_min := v_version.min_value;
  v_target := v_version.target_value;

  if g.metric = 'trainings_per_week' then
    select count(*) filter (where w.finished and w.state <> 'paused')::integer,
           count(*) filter (where w.finished and w.state <> 'paused' and w.done >= w.min_needed)::integer,
           count(*) filter (where w.finished and w.state = 'target_reached')::integer,
           -- A week counts up to its target only: no saving up for later weeks.
           coalesce(sum(least(w.done, w.target_needed))
                      filter (where w.finished and w.state <> 'paused'), 0)::integer,
           coalesce(sum(w.min_needed) filter (where w.finished and w.state <> 'paused'), 0)::integer,
           coalesce(sum(w.target_needed) filter (where w.finished and w.state <> 'paused'), 0)::integer,
           max(w.done) filter (where not w.finished),
           max(w.min_needed) filter (where not w.finished),
           max(w.target_needed) filter (where not w.finished)
      into v_counted, v_min_met, v_target_met, v_done_total, v_min_total, v_target_total,
           v_week_done, v_week_min, v_week_target
      from private.goal_training_weeks(g, p_today, p_time_zone) w;
    v_unit := 'weeks';
    if v_min is null then
      v_min_met := null;
    end if;
    if v_counted > 0 then
      v_cur := round(v_done_total::numeric / v_counted, 1);
      v_progress := round(v_done_total * 100.0 / nullif(v_target_total, 0), 1);
      v_status := case
        when v_done_total >= v_target_total then 'target_reached'
        when v_min is null then 'not_reached'
        when v_done_total >= v_min_total then 'min_reached'
        else 'below_min'
      end;
      v_on_track := v_done_total >= case when v_min is null then v_target_total else v_min_total end;
    end if;

  elsif g.metric = 'habit_rate' then
    if v_eval >= g.starts_on then
      select q.counted, q.met, q.quota_pct, q.count_unit
        into v_counted, v_target_met, v_cur, v_unit
        from private.goal_habit_quota(g.user_id, g.habit_id, g.starts_on, v_eval, p_today, p_time_zone) q;
    end if;
    if v_cur is not null then
      v_progress := round(v_cur / nullif(v_target, 0) * 100, 1);
      v_status := case
        when v_cur >= v_target then 'target_reached'
        when v_min is null then 'not_reached'
        when v_cur >= v_min then 'min_reached'
        else 'below_min'
      end;
      v_on_track := v_cur >= coalesce(v_min, v_target);
    end if;

  else
    -- Levels
    if g.metric = 'body_weight' then
      select t.trend_kg, t.on_date into v_cur, v_cur_on
        from private.weight_trend(g.user_id, g.starts_on, v_eval) t
       order by t.on_date desc limit 1;
    elsif g.metric = 'body_measurement' then
      select m.value, c.on_date into v_cur, v_cur_on
        from public.body_measurements m
        join public.body_checkins c on c.id = m.checkin_id
       where c.user_id = g.user_id and m.kind = g.measurement_kind and not c.skipped
         and c.on_date between g.starts_on and v_eval
       order by c.on_date desc limit 1;
    elsif g.metric = 'exercise_best' then
      select x.value, x.on_date, x.weight_kg, x.reps, x.duration_seconds
        into v_cur, v_cur_on, v_best_kg, v_best_reps, v_best_seconds
        from private.goal_exercise_days(g.user_id, g.exercise_id, g.device_id, g.reps,
                                        g.starts_on, v_eval, p_time_zone) x
       order by x.value desc, x.on_date limit 1;
    end if;

    v_dir := sign(v_target - g.start_value);
    -- The goal line (waypoints, kinks at target changes) on the day judged.
    v_expected := private.goal_line_value(g, v_eval);
    if v_cur is not null and v_dir <> 0 then
      v_progress := round((v_cur - g.start_value) / (v_target - g.start_value) * 100, 1);
      v_status := case
        when (v_cur - v_target) * v_dir >= 0 then 'target_reached'
        when v_min is null then 'not_reached'
        when (v_cur - v_min) * v_dir >= 0 then 'min_reached'
        else 'below_min'
      end;
      v_on_track := (v_cur - v_expected) * v_dir >= 0;
    end if;
  end if;

  return query select v_eval, v_phase, v_min, v_target, v_cur, v_cur_on, v_expected, v_progress,
                      v_status, v_on_track, v_counted, v_min_met, v_target_met, v_unit,
                      v_week_done, v_week_min, v_week_target, v_best_kg, v_best_reps,
                      v_best_seconds;
end;
$$;

-- The history reads the same line for expected_value (otherwise unchanged; latest
-- definition: 20261130100100_goals.sql).
create or replace function public.goal_history(
  p_goal_id uuid,
  p_today date default current_date,
  p_time_zone text default 'Europe/Berlin'
)
returns table (
  on_date date,
  value numeric,
  min_value numeric,
  target_value numeric,
  expected_value numeric,
  progress_pct numeric,
  state text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  g public.goals;
  v_eval date;
  v_hidden boolean;
  v_dates date[];
  v_vals numeric[];
begin
  select * into g from public.goals x where x.id = p_goal_id;
  if not found or not private.can_view_goal(g.user_id, g.visibility, g.archived_at) then
    return;
  end if;
  v_eval := least(p_today, g.ends_on);
  v_hidden := private.goal_values_hidden(g.user_id, g.metric);

  if g.metric = 'trainings_per_week' then
    return query
      select w.week_start, w.done::numeric, w.min_needed::numeric, w.target_needed::numeric,
             null::numeric,
             round(w.done * 100.0 / nullif(w.target_needed, 0), 1),
             w.state
        from private.goal_training_weeks(g, p_today, p_time_zone) w
       order by w.week_start;

  elsif g.metric = 'habit_rate' then
    return query
      with weeks as (
        select date_trunc('week', d::timestamp)::date as week_start,
               least(max(d::date), v_eval) as week_end
          from generate_series(g.starts_on, v_eval, interval '1 day') d
         group by 1
      ),
      quota as (
        select w.week_start, w.week_end, q.quota_pct, q.counted,
               private.goal_version_at(g.id, w.week_end) as v
          from weeks w
          cross join lateral private.goal_habit_quota(
            g.user_id, g.habit_id, greatest(w.week_start, g.starts_on), w.week_end, p_today,
            p_time_zone) q
      )
      select q.week_start, q.quota_pct, (q.v).min_value, (q.v).target_value, null::numeric,
             round(q.quota_pct / nullif((q.v).target_value, 0) * 100, 1),
             case
               when q.week_start + 6 >= p_today and coalesce(q.quota_pct < (q.v).target_value, true) then 'open'
               when q.counted = 0 then 'paused'
               when q.quota_pct >= (q.v).target_value then 'target_reached'
               when (q.v).min_value is null then 'not_reached'
               when q.quota_pct >= (q.v).min_value then 'min_reached'
               else 'below_min'
             end
        from quota q
       order by q.week_start;

  else
    select array_agg(k.on_date order by k.on_date), array_agg(k.value order by k.on_date)
      into v_dates, v_vals
      from private.goal_line_knots(g) k;
    return query
      with points as (
        select t.on_date, t.trend_kg as value
          from private.weight_trend(g.user_id, g.starts_on, v_eval) t
         where g.metric = 'body_weight'
        union all
        select c.on_date, m.value
          from public.body_measurements m
          join public.body_checkins c on c.id = m.checkin_id
         where g.metric = 'body_measurement'
           and c.user_id = g.user_id and m.kind = g.measurement_kind and not c.skipped
           and c.on_date between g.starts_on and v_eval
        union all
        select x.on_date, x.value
          from private.goal_exercise_days(g.user_id, g.exercise_id, g.device_id, g.reps,
                                          g.starts_on, v_eval, p_time_zone) x
         where g.metric = 'exercise_best'
      ),
      judged as (
        select p.on_date, p.value, v.min_value, v.target_value,
               sign(v.target_value - g.start_value) as dir,
               round(private.line_value_at(v_dates, v_vals, p.on_date), 2) as expected
          from points p
          cross join lateral private.goal_version_at(g.id, p.on_date) v
      )
      select j.on_date,
             case when not v_hidden then j.value end,
             case when not v_hidden then j.min_value end,
             case when not v_hidden then j.target_value end,
             case when not v_hidden then j.expected end,
             case when j.dir <> 0 then
               round((j.value - g.start_value) / (j.target_value - g.start_value) * 100, 1) end,
             case
               when j.dir = 0 then null
               when (j.value - j.target_value) * j.dir >= 0 then 'target_reached'
               when j.min_value is null then 'not_reached'
               when (j.value - j.min_value) * j.dir >= 0 then 'min_reached'
               else 'below_min'
             end
        from judged j
       order by j.on_date;
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- Reading and writing the line
-- ---------------------------------------------------------------------------

-- The knots of a goal's line for a chart or the value on another day (straight between
-- two knots; before the first and after the last: their value). Same access as
-- goal_progress (nothing for a goal I may not see; nothing for rates); value null where
-- goal_progress hides expected_value (weight not shared in kg, body measurements). waypoint:
-- an explicit waypoint (false: start, end, or a target change).
create function public.goal_line(p_goal_id uuid)
returns table (
  on_date date,
  value numeric,
  waypoint boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select k.on_date,
         case when not private.goal_values_hidden(g.user_id, g.metric) then round(k.value, 2) end,
         exists (select 1 from public.goal_waypoints w
                  where w.goal_id = g.id and w.on_date = k.on_date)
    from public.goals g
   cross join lateral private.goal_line_knots(g) k
   where g.id = p_goal_id
     and private.can_view_goal(g.user_id, g.visibility, g.archived_at)
   order by k.on_date;
$$;

-- Replaces all waypoints of one of my level goals (p_points: [{on_date, value}], [] or null:
-- none – the straight line again). Through private.can_edit_goal (a locked season goal
-- raises season_goal_locked there). Each day strictly inside the period, no day twice, each
-- value from the start value to the target valid at the goal's end (both inclusive, in the
-- goal's direction).
create function public.set_goal_waypoints(p_goal_id uuid, p_points jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.goals;
  v_target numeric;
  v_dir numeric;
  v_point jsonb;
  v_day date;
  v_value numeric;
  v_days date[] := '{}';
begin
  if not private.can_edit_goal(p_goal_id) then
    raise exception 'goal_not_found' using errcode = '42501';
  end if;
  select * into g from public.goals x where x.id = p_goal_id;
  if g.start_value is null
     or not exists (select 1 from public.goal_metrics m where m.key = g.metric and m.kind = 'level') then
    raise exception 'waypoints_only_for_levels' using errcode = '22023';
  end if;
  if p_points is not null and jsonb_typeof(p_points) <> 'array' then
    raise exception 'invalid_waypoints' using errcode = '22023';
  end if;
  v_target := (private.goal_version_at(g.id, g.ends_on)).target_value;
  v_dir := sign(v_target - g.start_value);

  for v_point in select e from jsonb_array_elements(coalesce(p_points, '[]'::jsonb)) e loop
    begin
      v_day := (v_point ->> 'on_date')::date;
      v_value := (v_point ->> 'value')::numeric;
    exception when others then
      raise exception 'invalid_waypoints' using errcode = '22023';
    end;
    if v_day is null or v_value is null then
      raise exception 'invalid_waypoints' using errcode = '22023';
    end if;
    if v_day <= g.starts_on or v_day >= g.ends_on then
      raise exception 'waypoint_outside_period' using errcode = '22023';
    end if;
    if v_day = any (v_days) then
      raise exception 'duplicate_waypoint' using errcode = '22023';
    end if;
    if (v_value - g.start_value) * v_dir < 0 or (v_target - v_value) * v_dir < 0 then
      raise exception 'waypoint_outside_range' using errcode = '22023';
    end if;
    v_days := v_days || v_day;
  end loop;

  delete from public.goal_waypoints w where w.goal_id = p_goal_id;
  insert into public.goal_waypoints (goal_id, on_date, value)
  select p_goal_id, (e ->> 'on_date')::date, (e ->> 'value')::numeric
    from jsonb_array_elements(coalesce(p_points, '[]'::jsonb)) e;
end;
$$;

revoke all on function private.line_value_at(date[], numeric[], date) from public, anon, authenticated;
revoke all on function private.goal_line_knots(public.goals) from public, anon, authenticated;
revoke all on function private.goal_line_value(public.goals, date) from public, anon, authenticated;
revoke all on function private.goal_figures(public.goals, date, text) from public, anon, authenticated;
revoke all on function public.goal_history(uuid, date, text) from public, anon;
revoke all on function public.goal_line(uuid) from public, anon;
revoke all on function public.set_goal_waypoints(uuid, jsonb) from public, anon;
grant execute on function public.goal_history(uuid, date, text) to authenticated;
grant execute on function public.goal_line(uuid) to authenticated;
grant execute on function public.set_goal_waypoints(uuid, jsonb) to authenticated;
