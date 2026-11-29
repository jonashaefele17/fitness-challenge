-- Baustein 8e-3 (seasons, social): own stage targets. An own stage target of a level season
-- goal (weight, strength, body measurement) is a waypoint of its goal line (goals module,
-- 20261207100000) on the last day of a stage. Nothing new is stored.
--
-- When they can be set:
--   * In my setup (not locked): through the goals module's set_goal_waypoints, as any change
--     of the goal (no feed event).
--   * Once locked: only inside my adjustment window (20261208100100), only for the current
--     and the coming stages, through adjust_season_goal_waypoints. The plain
--     set_goal_waypoints stays refused (private.can_edit_goal opens a locked goal only for
--     the transaction that marks it, as adjust_season_goal does).
--   * The past is never rewritten. Waypoints before the stage's start stay as they are, and
--     before the coming ones change, the line is pinned where it stands on the last day of
--     the stage before (a waypoint with the line's value there, unless one exists): a line
--     piece reaching from the past into the coming stages would otherwise move with them.
--
-- A target change in the window (adjust_season_goal, now with p_keep_waypoints):
--   * false (the default, also for older callers): "Neu aufteilen" – every own target from the
--     stage's start on is removed; the line runs straight towards the new target.
--   * true: "Meine Etappenziele behalten" – the coming own targets that still lie between the
--     line's value at the stage's start (before the change) and the new target (both
--     inclusive; and between start value and new target) stay, the others are removed.
--   It returns the days of the own targets it removed (in date order).
--   Worked example (supabase/tests/season_stage_targets.test.sql): 85 → 80 kg over 168 days
--   in six stages of 28 days; in the window of stage 2 the own targets are 83 (end of stage
--   2), 81.5 (stage 3) and 80.5 (stage 5), the line pinned at 84.02 on the end of stage 1,
--   so it stands at 83.98 on the window's first day. New target 81: keep leaves 83 and 81.5
--   (between 83.98 and 81) and removes 80.5 (beyond 81) – at the end of stage 4 the line is
--   then 81.33 (81.5 → 81); re-split removes all three – the line runs straight from 83.99
--   to 81 and gives 82.21 there. In both cases the line before the stage is unchanged.
-- Feed: "season_goal_adjusted" once per goal and stage across target and waypoint changes
-- (the existing guard); nothing in the setup.
-- Also: a season's grid (start, end, stage length) changes only before its start; waypoints of
-- its goals that no longer sit on a stage's last day are then removed, and the period and
-- version resets of season goals prune waypoints as update_goal does.
--
--   private.season_goal_reset_versions (replaced: + pruning)
--   private.on_season_grid_changed + trigger seasons_after_grid_change (new)
--   private.season_goal_freeze_past (new)
--   public.adjust_season_goal (replaced: + p_keep_waypoints, returns date[])
--   public.adjust_season_goal_waypoints (new)

-- ---------------------------------------------------------------------------
-- Waypoints follow season goals (latest definition: 20261201100100_seasons.sql)
-- ---------------------------------------------------------------------------

-- A season goal keeps one version, valid from its start; waypoints that no longer fit the
-- goal (period, the one target) are removed.
create or replace function private.season_goal_reset_versions(p_goal_id uuid, p_from date)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.goal_versions v
   where v.goal_id = p_goal_id
     and v.valid_from <> (select max(x.valid_from) from public.goal_versions x
                           where x.goal_id = p_goal_id);
  update public.goal_versions v set valid_from = p_from where v.goal_id = p_goal_id;
  perform private.prune_goal_waypoints(p_goal_id);
end;
$$;

-- Before the start the admin may move the season or change its stage length: own stage
-- targets that no longer sit on a stage's last day are removed (a started season's grid is
-- fixed).
create function private.on_season_grid_changed()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if private.season_today(new.time_zone) >= new.starts_on then
    return null;
  end if;
  delete from public.goal_waypoints w
   using public.season_goals sg
   where sg.season_id = new.id and w.goal_id = sg.goal_id
     and not exists (select 1
                       from private.season_stage_grid(new.starts_on, new.ends_on, new.stage_weeks) t
                      where t.ends_on = w.on_date);
  return null;
end;
$$;

create trigger seasons_after_grid_change
  after update of starts_on, ends_on, stage_weeks on public.seasons
  for each row
  when ((new.starts_on, new.ends_on, new.stage_weeks)
        is distinct from (old.starts_on, old.ends_on, old.stage_weeks))
  execute function private.on_season_grid_changed();

-- ---------------------------------------------------------------------------
-- The window
-- ---------------------------------------------------------------------------

-- Pins a level goal's line on the last day of the stage before p_stage_starts_on (a waypoint
-- with the line's value there) unless a waypoint is there already or that day is not inside
-- the goal's period. No access check: callers check.
create function private.season_goal_freeze_past(p_goal public.goals, p_stage_starts_on date)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.goal_waypoints (goal_id, on_date, value)
  select p_goal.id, p_stage_starts_on - 1, v.value
    from (select private.goal_line_value(p_goal, p_stage_starts_on - 1) as value) v
   where p_stage_starts_on - 1 > p_goal.starts_on
     and p_stage_starts_on - 1 < p_goal.ends_on
     and v.value is not null
  on conflict (goal_id, on_date) do nothing;
$$;

drop function public.adjust_season_goal(uuid, numeric, numeric);

-- Changes target and minimum of one of my locked season goals while my window is open
-- (raises season_window_closed otherwise). Everything else of the goal stays: update_goal
-- gets its start value, period and visibility unchanged, and the stage's start as the day
-- the new values apply from. Values as update_goal checks them; saving the values valid
-- before the stage again removes the stage's version (undo). Own stage targets from the
-- stage's start on, when the target changes (a new minimum alone leaves them):
-- p_keep_waypoints false (default) removes them, true keeps those that
-- still lie between the line's value at the stage's start and the new target (see the
-- header). Returns the days of the removed ones. Posts "season_goal_adjusted" once per goal
-- and stage (no values in it).
create function public.adjust_season_goal(
  p_goal_id uuid,
  p_min_value numeric,
  p_target_value numeric,
  p_keep_waypoints boolean default false
)
returns date[]
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  g public.goals;
  w record;
  v_now public.goal_versions;
  v_from_value numeric;
  v_removed date[];
begin
  select * into g from public.goals x
   where x.id = p_goal_id and x.user_id = v_user and x.archived_at is null;
  if not found then
    raise exception 'goal_not_found' using errcode = '42501';
  end if;
  select * into w from private.season_goal_window(p_goal_id);
  if w.season_id is null then
    raise exception 'season_window_closed' using errcode = '22023';
  end if;
  v_now := private.goal_version_at(g.id, w.stage_starts_on);
  if v_now.min_value is not distinct from p_min_value
     and v_now.target_value = p_target_value then
    return '{}';
  end if;

  -- The coming own stage targets that do not stay (the line before the change decides; a
  -- change of the minimum alone leaves them).
  v_from_value := private.goal_line_value(g, w.stage_starts_on);
  select coalesce(array_agg(x.on_date order by x.on_date), '{}') into v_removed
    from public.goal_waypoints x
   where x.goal_id = g.id
     and v_now.target_value <> p_target_value
     and x.on_date >= w.stage_starts_on
     and not coalesce(
       p_keep_waypoints
       and x.value between least(v_from_value, p_target_value)
                       and greatest(v_from_value, p_target_value)
       and x.value between least(g.start_value, p_target_value)
                       and greatest(g.start_value, p_target_value),
       false);
  if cardinality(v_removed) > 0 then
    perform private.season_goal_freeze_past(g, w.stage_starts_on);
    delete from public.goal_waypoints x where x.goal_id = g.id and x.on_date = any (v_removed);
  end if;

  perform set_config('app.season_adjustment', p_goal_id::text, true);
  perform public.update_goal(g.id, g.starts_on, g.ends_on, g.start_value, p_min_value,
                             p_target_value, g.visibility, w.stage_starts_on);
  perform set_config('app.season_adjustment', '', true);

  insert into public.feed_events (group_id, actor_id, type, target_type, target_id, data)
  select w.group_id, v_user, 'season_goal_adjusted', 'goal', g.id,
         jsonb_build_object('seasonId', w.season_id, 'metric', g.metric,
                            'stage', w.stage_number)
   where not exists (select 1 from public.feed_events e
                      where e.type = 'season_goal_adjusted' and e.target_id = g.id
                        and e.data ->> 'stage' = w.stage_number::text)
  on conflict do nothing;
  return v_removed;
end;
$$;

-- Sets the own stage targets of one of my locked level season goals while my window is open
-- (raises season_window_closed otherwise): p_points ([{on_date, value}], [] or null: none –
-- "Zurück auf automatisch") replaces every waypoint dated on or after the current stage's
-- start; those before stay. Each day must be the last day of a stage of the season that
-- ends inside the goal's period (not its end: that is the target) – waypoint_not_stage_end
-- – and not before the current stage's start (waypoint_stage_over); no day twice; each value
-- from the start value to the target valid on its day (both inclusive). The line is pinned
-- at the end of the stage before (see the header). No change: nothing happens. Posts
-- "season_goal_adjusted" once per goal and stage, as adjust_season_goal.
create function public.adjust_season_goal_waypoints(p_goal_id uuid, p_points jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  g public.goals;
  s public.seasons;
  w record;
  v_point jsonb;
  v_day date;
  v_value numeric;
  v_days date[] := '{}';
  v_values numeric[] := '{}';
  v_old jsonb;
  v_new jsonb;
begin
  select * into g from public.goals x
   where x.id = p_goal_id and x.user_id = v_user and x.archived_at is null;
  if not found then
    raise exception 'goal_not_found' using errcode = '42501';
  end if;
  select * into w from private.season_goal_window(p_goal_id);
  if w.season_id is null then
    raise exception 'season_window_closed' using errcode = '22023';
  end if;
  if g.start_value is null
     or not exists (select 1 from public.goal_metrics m where m.key = g.metric and m.kind = 'level') then
    raise exception 'waypoints_only_for_levels' using errcode = '22023';
  end if;
  if p_points is not null and jsonb_typeof(p_points) <> 'array' then
    raise exception 'invalid_waypoints' using errcode = '22023';
  end if;
  select * into s from public.seasons x where x.id = w.season_id;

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
    if v_day <= g.starts_on or v_day >= g.ends_on
       or not exists (select 1
                        from private.season_stage_grid(s.starts_on, s.ends_on, s.stage_weeks) t
                       where t.ends_on = v_day) then
      raise exception 'waypoint_not_stage_end' using errcode = '22023';
    end if;
    if v_day < w.stage_starts_on then
      raise exception 'waypoint_stage_over' using errcode = '22023';
    end if;
    if v_day = any (v_days) then
      raise exception 'duplicate_waypoint' using errcode = '22023';
    end if;
    if not private.goal_waypoint_fits(g, v_day, v_value) then
      raise exception 'waypoint_outside_range' using errcode = '22023';
    end if;
    v_days := v_days || v_day;
    v_values := v_values || round(v_value, 2);
  end loop;

  select coalesce(jsonb_agg(jsonb_build_array(x.on_date, x.value) order by x.on_date), '[]')
    into v_old
    from public.goal_waypoints x
   where x.goal_id = g.id and x.on_date >= w.stage_starts_on;
  select coalesce(jsonb_agg(jsonb_build_array(u.d, u.v) order by u.d), '[]')
    into v_new
    from unnest(v_days, v_values) u (d, v);
  if v_old = v_new then
    return;
  end if;

  perform private.season_goal_freeze_past(g, w.stage_starts_on);
  perform set_config('app.season_adjustment', p_goal_id::text, true);
  -- The same check as every change of a goal (open for this transaction only).
  if not private.can_edit_goal(g.id) then
    raise exception 'goal_not_found' using errcode = '42501';
  end if;
  delete from public.goal_waypoints x where x.goal_id = g.id and x.on_date >= w.stage_starts_on;
  insert into public.goal_waypoints (goal_id, on_date, value)
  select g.id, u.d, u.v from unnest(v_days, v_values) u (d, v);
  perform set_config('app.season_adjustment', '', true);

  insert into public.feed_events (group_id, actor_id, type, target_type, target_id, data)
  select w.group_id, v_user, 'season_goal_adjusted', 'goal', g.id,
         jsonb_build_object('seasonId', w.season_id, 'metric', g.metric,
                            'stage', w.stage_number)
   where not exists (select 1 from public.feed_events e
                      where e.type = 'season_goal_adjusted' and e.target_id = g.id
                        and e.data ->> 'stage' = w.stage_number::text)
  on conflict do nothing;
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------
revoke all on function private.season_goal_reset_versions(uuid, date) from public, anon, authenticated;
revoke all on function private.on_season_grid_changed() from public, anon, authenticated;
revoke all on function private.season_goal_freeze_past(public.goals, date) from public, anon, authenticated;
revoke all on function public.adjust_season_goal(uuid, numeric, numeric, boolean) from public, anon;
revoke all on function public.adjust_season_goal_waypoints(uuid, jsonb) from public, anon;
grant execute on function public.adjust_season_goal(uuid, numeric, numeric, boolean) to authenticated;
grant execute on function public.adjust_season_goal_waypoints(uuid, jsonb) to authenticated;
