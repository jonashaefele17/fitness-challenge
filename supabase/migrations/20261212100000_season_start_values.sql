-- Seasons: the first measurement in the start window sets the start value.
--
-- A weight goal's start typed in during the setup is a guess; the season's first day is
-- when people step on the scale and take their first Zwischenstand. So, for a participant
-- whose goals are not locked yet (the start window, private.season_member_locked):
--
--   * the first day weighed from their start on sets the start value of their season goals
--     "body_weight" (the 7-day trend of that day, as everywhere a weight goal is measured);
--   * the first Zwischenstand from their start on sets the start value of their season goals
--     "body_measurement" for the kinds measured in it.
--
-- Only that first day counts: saving or correcting a measurement of that day applies it
-- (again); later days change nothing, so a start value set by hand afterwards stays. When
-- the measured value does not fit minimum and target (the target would lie on the other
-- side of the start, or the minimum outside of start and target), nothing is changed. Either way the person is told in the app (a notification
-- without a push: it answers something they just did).
--
-- The season layer hangs this on the personal tables (triggers on weigh_ins and
-- body_measurements); the personal modules know nothing about it. A failure here never
-- blocks saving a measurement.

create function private.apply_season_start_value(
  p_user_id uuid,
  p_metric text,
  p_kind text,
  p_day date
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  v_first date;
  v_value numeric;
  v_ver public.goal_versions;
  v_event text;
  v_label text;
begin
  -- Only for what the person saves themselves (update_goal checks the owner).
  if p_user_id is null or (select auth.uid()) is distinct from p_user_id then
    return;
  end if;
  for r in
    select g.id, g.starts_on, g.ends_on, g.start_value, g.visibility,
           s.id as season_id, s.group_id, m.starts_on as my_start,
           least(m.starts_on + 2, s.ends_on) as window_end
      from public.season_goals sg
      join public.seasons s on s.id = sg.season_id
      join public.season_members m on m.season_id = s.id and m.user_id = sg.user_id
      join public.goals g on g.id = sg.goal_id
     where sg.user_id = p_user_id
       and g.metric = p_metric
       and g.measurement_kind is not distinct from p_kind
       and g.archived_at is null
       and s.cancelled_at is null
       and p_day between m.starts_on and least(m.starts_on + 2, s.ends_on)
       and not private.season_member_locked(s.id, p_user_id)
  loop
    v_first := null;
    v_value := null;
    if p_metric = 'body_weight' then
      select t.on_date, round(t.trend_kg, 1) into v_first, v_value
        from private.weight_trend(p_user_id, r.my_start, r.window_end) t
       where t.on_date >= r.my_start
       order by t.on_date
       limit 1;
    else
      select c.on_date, bm.value into v_first, v_value
        from public.body_checkins c
        join public.body_measurements bm on bm.checkin_id = c.id
       where c.user_id = p_user_id and not c.skipped and bm.kind = p_kind
         and c.on_date between r.my_start and r.window_end
       order by c.on_date
       limit 1;
    end if;
    continue when v_value is null or v_first <> p_day or v_value = r.start_value;

    select * into v_ver from public.goal_versions v
     where v.goal_id = r.id order by v.valid_from desc limit 1;
    if r.start_value is not null
       and sign(v_ver.target_value - v_value) <> sign(v_ver.target_value - r.start_value) then
      -- The target now lies on the other side of the start (or on it): the goal would turn
      -- from losing into gaining. Left as it is.
      v_event := 'season_start_value_conflict';
    else
      begin
        perform public.update_goal(r.id, r.starts_on, r.ends_on, v_value, v_ver.min_value,
                                   v_ver.target_value, r.visibility, r.starts_on);
        v_event := 'season_start_value';
      exception when sqlstate '22023' then
        -- The minimum no longer fits the measured start: left as it is.
        v_event := 'season_start_value_conflict';
      end;
    end if;

    v_label := case when p_metric = 'body_weight'
                 then (select gm.label from public.goal_metrics gm where gm.key = p_metric)
                 else (select k.label from public.body_measurement_kinds k where k.key = p_kind)
               end;
    insert into public.notifications
      (recipient_id, group_id, category, event, target_type, target_id, data,
       pushed_at, push_skipped)
    values (p_user_id, r.group_id, 'seasons', v_event, 'goal', r.id,
            jsonb_build_object(
              'preview', format('%s · %s %s', v_label,
                                replace(to_char(v_value, 'FM9990.0'), '.', ','),
                                private.goal_unit(p_metric, null, p_kind)),
              'seasonId', r.season_id),
            now(), true);
  end loop;
end;
$$;

create function private.on_weigh_in_season_start()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  begin
    perform private.apply_season_start_value(new.user_id, 'body_weight', null, new.measured_on);
  exception when others then
    raise warning 'season start value (weight) skipped: %', sqlerrm;
  end;
  return null;
end;
$$;

create trigger weigh_ins_season_start
  after insert or update of weight_kg, measured_on, scale_id on public.weigh_ins
  for each row execute function private.on_weigh_in_season_start();

create function private.on_body_measurement_season_start()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid;
  v_day date;
begin
  begin
    select c.user_id, c.on_date into v_user, v_day
      from public.body_checkins c where c.id = new.checkin_id and not c.skipped;
    if v_user is not null then
      perform private.apply_season_start_value(v_user, 'body_measurement', new.kind, v_day);
    end if;
  exception when others then
    raise warning 'season start value (measurement) skipped: %', sqlerrm;
  end;
  return null;
end;
$$;

create trigger body_measurements_season_start
  after insert or update of value on public.body_measurements
  for each row execute function private.on_body_measurement_season_start();

revoke all on function private.apply_season_start_value(uuid, text, text, date) from public, anon, authenticated;
revoke all on function private.on_weigh_in_season_start() from public, anon, authenticated;
revoke all on function private.on_body_measurement_season_start() from public, anon, authenticated;
