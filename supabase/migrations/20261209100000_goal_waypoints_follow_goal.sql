-- Baustein 8e-3 (goals, personal): waypoints follow their goal. Personal only: nothing here
-- references seasons or any social table (rule 13).
--
-- A waypoint (20261207100000) must lie strictly inside its goal's period and between the
-- start value and the target valid on its own day (both inclusive, in the goal's direction).
-- set_goal_waypoints checks this when writing; this migration keeps it true when the goal
-- itself changes afterwards:
--   * update_goal (and everything that goes through it) removes, after the change, every
--     waypoint of the goal that no longer fits – a new period, start value or target never
--     leaves a waypoint outside start…target or outside the period. A waypoint before a
--     later target change is judged by the target valid on its day (the old one): the line
--     ran towards that target there, and the past is not rewritten.
--   * private.prune_goal_waypoints is the one place for that rule; other modules that change
--     a goal's period or versions directly call it too.
--
--   private.goal_waypoint_fits / private.prune_goal_waypoints (new)
--   public.update_goal (replaced: + the pruning at the end)

-- Whether a waypoint (day, value) fits a goal as it is now (no access check).
create function private.goal_waypoint_fits(p_goal public.goals, p_on date, p_value numeric)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    p_on > p_goal.starts_on and p_on < p_goal.ends_on
      and p_value between least(p_goal.start_value, v.target_value)
                      and greatest(p_goal.start_value, v.target_value),
    false)
    from (select (private.goal_version_at(p_goal.id, p_on)).target_value) v (target_value);
$$;

-- Removes the waypoints of a goal that no longer fit it (see the header). Returns how many.
-- No access check: callers check.
create function private.prune_goal_waypoints(p_goal_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.goals;
  v_n integer;
begin
  select * into g from public.goals x where x.id = p_goal_id;
  if not found then
    return 0;
  end if;
  delete from public.goal_waypoints w
   where w.goal_id = p_goal_id
     and not private.goal_waypoint_fits(g, w.on_date, w.value);
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;

-- Changes a goal (body as in 20261130100100_goals.sql plus the pruning at the end). Period,
-- start value and visibility are changed as they are (they describe the goal); minimum and
-- target get a new version from p_valid_from on (default: today; not before the start), so
-- the days and weeks before keep the old rule. A version that ends up equal to the one before
-- it is removed (undo by saving the old values again leaves no trace). Waypoints that no
-- longer fit the changed goal are removed.
create or replace function public.update_goal(
  p_goal_id uuid,
  p_starts_on date,
  p_ends_on date,
  p_start_value numeric,
  p_min_value numeric,
  p_target_value numeric,
  p_visibility text,
  p_valid_from date default current_date
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.goals;
  v_from date;
  v_prev public.goal_versions;
begin
  if not private.can_edit_goal(p_goal_id) then
    raise exception 'goal_not_found' using errcode = '42501';
  end if;
  select * into g from public.goals x where x.id = p_goal_id;
  if p_starts_on is null or p_ends_on is null or p_ends_on <= p_starts_on then
    raise exception 'invalid_period' using errcode = '22023';
  end if;
  perform private.check_goal_values(g.metric, p_start_value, p_min_value, p_target_value);

  update public.goals
     set starts_on = p_starts_on, ends_on = p_ends_on, start_value = p_start_value,
         visibility = coalesce(p_visibility, g.visibility)
   where id = p_goal_id;

  v_from := greatest(coalesce(p_valid_from, current_date), p_starts_on);
  -- The first version starts with the goal.
  if not exists (select 1 from public.goal_versions v
                  where v.goal_id = p_goal_id and v.valid_from < v_from) then
    v_from := (select min(v.valid_from) from public.goal_versions v where v.goal_id = p_goal_id);
  end if;
  insert into public.goal_versions (goal_id, valid_from, min_value, target_value)
  values (p_goal_id, v_from, p_min_value, p_target_value)
  on conflict (goal_id, valid_from) do update
    set min_value = excluded.min_value, target_value = excluded.target_value;

  select * into v_prev from public.goal_versions v
   where v.goal_id = p_goal_id and v.valid_from < v_from
   order by v.valid_from desc limit 1;
  if found and v_prev.min_value is not distinct from p_min_value
     and v_prev.target_value = p_target_value then
    delete from public.goal_versions v where v.goal_id = p_goal_id and v.valid_from = v_from;
  end if;

  perform private.prune_goal_waypoints(p_goal_id);
end;
$$;

revoke all on function private.goal_waypoint_fits(public.goals, date, numeric) from public, anon, authenticated;
revoke all on function private.prune_goal_waypoints(uuid) from public, anon, authenticated;
revoke all on function public.update_goal(uuid, date, date, numeric, numeric, numeric, text, date) from public, anon;
grant execute on function public.update_goal(uuid, date, date, numeric, numeric, numeric, text, date) to authenticated;
