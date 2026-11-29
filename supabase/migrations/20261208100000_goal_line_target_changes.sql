-- Baustein 8e-2 (goals, personal): the goal line tells where its target changed, so a chart
-- can mark an adjustment ("Ziel angepasst: 80 → 82 kg"). Personal only: nothing here
-- references seasons or any social table (rule 13).
--
-- public.goal_line (20261207100000) gains three columns, everything else is unchanged:
--   target_change: a later version of the goal begins on this knot's day (inside the period,
--                  not on its first or last day) – the kink of a target change
--   target_before / target_after: the target valid the day before and from that day (null
--                  where goal_progress hides values, and on knots without a change)
-- A change of the minimum alone also begins a version: target_change is true with equal
-- targets (the chart then says "Mindestziel angepasst").

drop function public.goal_line(uuid);

create function public.goal_line(p_goal_id uuid)
returns table (
  on_date date,
  value numeric,
  waypoint boolean,
  target_change boolean,
  target_before numeric,
  target_after numeric
)
language sql
stable
security definer
set search_path = ''
as $$
  select k.on_date,
         case when not x.hidden then round(k.value, 2) end,
         exists (select 1 from public.goal_waypoints w
                  where w.goal_id = g.id and w.on_date = k.on_date),
         c.changed,
         case when c.changed and not x.hidden
              then (private.goal_version_at(g.id, k.on_date - 1)).target_value end,
         case when c.changed and not x.hidden
              then (private.goal_version_at(g.id, k.on_date)).target_value end
    from public.goals g
   cross join lateral (select private.goal_values_hidden(g.user_id, g.metric) as hidden) x
   cross join lateral private.goal_line_knots(g) k
   cross join lateral (
     select k.on_date > g.starts_on and k.on_date < g.ends_on
            and exists (select 1 from public.goal_versions v
                         where v.goal_id = g.id and v.valid_from = k.on_date) as changed
   ) c
   where g.id = p_goal_id
     and private.can_view_goal(g.user_id, g.visibility, g.archived_at)
   order by k.on_date;
$$;

revoke all on function public.goal_line(uuid) from public, anon;
grant execute on function public.goal_line(uuid) to authenticated;
