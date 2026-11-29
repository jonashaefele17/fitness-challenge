-- Baustein 8e-1 (seasons, social): stages of a season. A season is cut into stages of a
-- fixed number of whole weeks from its start (default 4; 2 to 8), the last one may be
-- shorter. The admin sets the length when creating a season and can change it until the
-- start, like the other frame fields. Stages are computed, never stored:
--   stage n: starts_on + (n − 1) · 7 · stage_weeks … the day before the next stage; the last
--   ends on the season's end. Late entrants run on the season's grid (no grid of their own).
-- What a stage asks of a goal is the goals module's business: a level goal's stage target is
-- its goal line (public.goal_line, 20261207100000) on the stage's last day.
--
--   seasons.stage_weeks
--   private.season_stage_grid  the stages of a period (pure)
--   season_stages              the stages of a season with the current one marked
--   group_seasons              + stage_weeks, stage_number / stage_count / stage_ends_on
--   create_season / update_season  + p_stage_weeks (last, with a default: old callers work)

alter table public.seasons
  add column stage_weeks smallint not null default 4 check (stage_weeks between 2 and 8);

-- The stages of a period cut into p_weeks whole weeks from its start (the last may be shorter).
create function private.season_stage_grid(p_starts_on date, p_ends_on date, p_weeks integer)
returns table (
  stage_number integer,
  starts_on date,
  ends_on date
)
language sql
immutable
set search_path = ''
as $$
  select k + 1,
         p_starts_on + 7 * p_weeks * k,
         least(p_starts_on + 7 * p_weeks * (k + 1) - 1, p_ends_on)
    from generate_series(0, (p_ends_on - p_starts_on) / (7 * p_weeks)) k
   where p_ends_on >= p_starts_on and p_weeks > 0
   order by k;
$$;

-- The stages of a season (members of its group and the super admin, as the other season
-- reads; nothing otherwise). is_current: p_today lies in it.
create function public.season_stages(p_season_id uuid, p_today date default current_date)
returns table (
  stage_number integer,
  starts_on date,
  ends_on date,
  is_current boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select t.stage_number, t.starts_on, t.ends_on, p_today between t.starts_on and t.ends_on
    from public.seasons s
   cross join lateral private.season_stage_grid(s.starts_on, s.ends_on, s.stage_weeks) t
   where s.id = p_season_id
     and (private.is_group_member(s.group_id) or private.is_super_admin())
   order by t.stage_number;
$$;

-- ---------------------------------------------------------------------------
-- Creating and changing (bodies as in 20261201100100_seasons.sql plus the stage length)
-- ---------------------------------------------------------------------------
drop function public.create_season(uuid, uuid, text, date, date, date, uuid[], boolean, integer, text[]);
drop function public.update_season(uuid, text, date, date, date, boolean, integer, text[]);

-- Creates a season of a group (group admins only). p_setup_opens_on null: today;
-- p_participants null: all group members; p_required_metrics null: the default
-- (trainings_per_week); p_stage_weeks: the stage length in weeks (2 to 8, default 4). The
-- start must not be in the past; seasons of a group do not overlap. Posts "season_announced"
-- and pushes the setup to the participants (when it is open). Returns the id.
create function public.create_season(
  p_id uuid,
  p_group_id uuid,
  p_name text,
  p_starts_on date,
  p_ends_on date,
  p_setup_opens_on date default null,
  p_participants uuid[] default null,
  p_weigh_weekly boolean default false,
  p_checkin_every_weeks integer default null,
  p_required_metrics text[] default null,
  p_stage_weeks integer default 4
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_tz text;
  v_today date;
  v_setup date;
  v_id uuid;
begin
  if v_user is null or not private.is_group_admin(p_group_id) then
    raise exception 'not_group_admin' using errcode = '42501';
  end if;
  v_tz := coalesce((select np.time_zone from public.notification_prefs np where np.user_id = v_user),
                   'Europe/Berlin');
  v_today := private.season_today(v_tz);
  v_setup := coalesce(p_setup_opens_on, v_today);
  if p_starts_on < v_today then
    raise exception 'start_in_the_past' using errcode = '22023';
  end if;
  if v_setup < v_today then
    raise exception 'invalid_setup_date' using errcode = '22023';
  end if;
  perform private.check_season(p_group_id, null, p_name, v_setup, p_starts_on, p_ends_on,
                               p_checkin_every_weeks, p_required_metrics);
  if coalesce(p_stage_weeks, 4) not between 2 and 8 then
    raise exception 'invalid_stage_weeks' using errcode = '22023';
  end if;
  if p_participants is not null and exists (
       select 1 from unnest(p_participants) u (id) where not private.is_member(p_group_id, u.id)) then
    raise exception 'participant_not_in_group' using errcode = '22023';
  end if;
  if p_id is not null and exists (select 1 from public.seasons s where s.id = p_id) then
    raise exception 'season_id_taken' using errcode = '23505';
  end if;

  insert into public.seasons (id, group_id, name, setup_opens_on, starts_on, ends_on,
                              weigh_weekly, checkin_every_weeks, time_zone, created_by,
                              stage_weeks)
  values (coalesce(p_id, gen_random_uuid()), p_group_id, btrim(p_name), v_setup, p_starts_on,
          p_ends_on, coalesce(p_weigh_weekly, false), p_checkin_every_weeks, v_tz, v_user,
          coalesce(p_stage_weeks, 4))
  returning id into v_id;
  if p_required_metrics is not null then
    update public.seasons
       set required_metrics = private.distinct_metrics(p_required_metrics)
     where id = v_id;
  end if;

  insert into public.season_members (season_id, user_id, starts_on)
  select v_id, gm.user_id, p_starts_on
    from public.group_members gm
   where gm.group_id = p_group_id
     and (p_participants is null or gm.user_id = any (p_participants));

  insert into public.feed_events (group_id, actor_id, type, target_type, target_id, data)
  values (p_group_id, v_user, 'season_announced', 'season', v_id, jsonb_build_object('seasonId', v_id));

  perform private.notify_season_setup(v_id, v_today, v_user, v_user);
  return v_id;
end;
$$;

-- Changes a season (group admins). Before the start everything; from the start day only the
-- name. Moving the start moves the participants' start and their goals' period with it;
-- changing the required metrics takes back "Bereit" of those now missing one.
-- p_stage_weeks null: unchanged.
create function public.update_season(
  p_season_id uuid,
  p_name text,
  p_starts_on date,
  p_ends_on date,
  p_setup_opens_on date,
  p_weigh_weekly boolean,
  p_checkin_every_weeks integer,
  p_required_metrics text[],
  p_stage_weeks integer default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s public.seasons;
  v_today date;
  v_member record;
  v_stage_weeks integer;
begin
  select * into s from public.seasons x where x.id = p_season_id;
  if not found or not private.is_group_admin(s.group_id) then
    raise exception 'not_group_admin' using errcode = '42501';
  end if;
  if s.cancelled_at is not null then
    raise exception 'season_cancelled' using errcode = '22023';
  end if;
  v_today := private.season_today(s.time_zone);
  v_stage_weeks := coalesce(p_stage_weeks, s.stage_weeks);

  if v_today >= s.starts_on then
    if p_starts_on is distinct from s.starts_on or p_ends_on is distinct from s.ends_on
       or p_setup_opens_on is distinct from s.setup_opens_on
       or p_weigh_weekly is distinct from s.weigh_weekly
       or p_checkin_every_weeks is distinct from s.checkin_every_weeks::integer
       or p_required_metrics is distinct from s.required_metrics
       or v_stage_weeks is distinct from s.stage_weeks::integer then
      raise exception 'season_started' using errcode = '22023';
    end if;
    if p_name is null or char_length(btrim(p_name)) not between 1 and 60 then
      raise exception 'invalid_name' using errcode = '22023';
    end if;
    update public.seasons set name = btrim(p_name) where id = p_season_id;
    return;
  end if;

  if p_starts_on < v_today then
    raise exception 'start_in_the_past' using errcode = '22023';
  end if;
  perform private.check_season(s.group_id, s.id, p_name, p_setup_opens_on, p_starts_on,
                               p_ends_on, p_checkin_every_weeks, p_required_metrics);
  if v_stage_weeks not between 2 and 8 then
    raise exception 'invalid_stage_weeks' using errcode = '22023';
  end if;
  update public.seasons
     set name = btrim(p_name), starts_on = p_starts_on, ends_on = p_ends_on,
         setup_opens_on = p_setup_opens_on, weigh_weekly = coalesce(p_weigh_weekly, false),
         checkin_every_weeks = p_checkin_every_weeks,
         required_metrics = private.distinct_metrics(p_required_metrics),
         stage_weeks = v_stage_weeks
   where id = p_season_id;
  update public.season_members m set starts_on = p_starts_on where m.season_id = p_season_id;
  if p_starts_on <> s.starts_on or p_ends_on <> s.ends_on then
    for v_member in select m.user_id from public.season_members m
                     where m.season_id = p_season_id order by m.user_id loop
      perform private.season_member_goal_periods(p_season_id, v_member.user_id);
    end loop;
  end if;
  update public.season_members m
     set ready_at = null
   where m.season_id = p_season_id and m.ready_at is not null
     and cardinality(private.season_missing_metrics(p_season_id, m.user_id)) > 0;
end;
$$;

-- ---------------------------------------------------------------------------
-- Reading: group_seasons with the stages (body as in 20261201100100_seasons.sql plus the
-- stage columns at the end)
-- ---------------------------------------------------------------------------
drop function public.group_seasons(uuid, date);

-- The seasons of a group, newest start first, with what is computed for a day (p_today:
-- the viewer's today):
--   phase: cancelled · announced (setup not open yet) · setup · running · ended
--   week_number (while running) of week_count; days_until_start / days_until_end
--   participant_count, ready_count
--   mine: is_participant, my_starts_on, my_late_entry, my_ready_at, my_locked (now),
--     my_missing_metrics (required metrics I have no season goal for)
--   stage_weeks; stage_number (while running, as season_stages) of stage_count;
--     stage_ends_on: the last day of the current stage (while running)
create function public.group_seasons(p_group_id uuid, p_today date default current_date)
returns table (
  id uuid,
  group_id uuid,
  name text,
  setup_opens_on date,
  starts_on date,
  ends_on date,
  weigh_weekly boolean,
  checkin_every_weeks integer,
  required_metrics text[],
  time_zone text,
  created_by uuid,
  cancelled_at timestamptz,
  created_at timestamptz,
  phase text,
  week_number integer,
  week_count integer,
  days_until_start integer,
  days_until_end integer,
  participant_count integer,
  ready_count integer,
  is_participant boolean,
  my_starts_on date,
  my_late_entry boolean,
  my_ready_at timestamptz,
  my_locked boolean,
  my_missing_metrics text[],
  stage_weeks integer,
  stage_number integer,
  stage_count integer,
  stage_ends_on date
)
language sql
stable
security definer
set search_path = ''
as $$
  select s.id, s.group_id, s.name, s.setup_opens_on, s.starts_on, s.ends_on, s.weigh_weekly,
         s.checkin_every_weeks::integer, s.required_metrics, s.time_zone, s.created_by,
         s.cancelled_at, s.created_at,
         case when s.cancelled_at is not null then 'cancelled'
              when p_today > s.ends_on then 'ended'
              when p_today >= s.starts_on then 'running'
              when p_today >= s.setup_opens_on then 'setup'
              else 'announced' end,
         case when p_today between s.starts_on and s.ends_on
              then (p_today - s.starts_on) / 7 + 1 end,
         (s.ends_on - s.starts_on) / 7 + 1,
         s.starts_on - p_today,
         s.ends_on - p_today,
         (select count(*)::integer from public.season_members m where m.season_id = s.id),
         (select count(*)::integer from public.season_members m
           where m.season_id = s.id and m.ready_at is not null),
         me.user_id is not null,
         me.starts_on,
         me.late_entry,
         me.ready_at,
         case when me.user_id is not null then private.season_member_locked(s.id, me.user_id) end,
         case when me.user_id is not null then private.season_missing_metrics(s.id, me.user_id) end,
         s.stage_weeks::integer,
         cur.stage_number,
         (s.ends_on - s.starts_on) / (7 * s.stage_weeks) + 1,
         cur.ends_on
    from public.seasons s
    left join public.season_members me
      on me.season_id = s.id and me.user_id = (select auth.uid())
    left join lateral (
      select t.stage_number, t.ends_on
        from private.season_stage_grid(s.starts_on, s.ends_on, s.stage_weeks) t
       where p_today between t.starts_on and t.ends_on
    ) cur on true
   where s.group_id = p_group_id
     and (private.is_group_member(p_group_id) or private.is_super_admin())
   order by s.starts_on desc, s.id;
$$;

revoke all on function private.season_stage_grid(date, date, integer) from public, anon, authenticated;
revoke all on function public.season_stages(uuid, date) from public, anon;
revoke all on function public.create_season(uuid, uuid, text, date, date, date, uuid[], boolean, integer, text[], integer) from public, anon;
revoke all on function public.update_season(uuid, text, date, date, date, boolean, integer, text[], integer) from public, anon;
revoke all on function public.group_seasons(uuid, date) from public, anon;
grant execute on function public.season_stages(uuid, date) to authenticated;
grant execute on function public.create_season(uuid, uuid, text, date, date, date, uuid[], boolean, integer, text[], integer) to authenticated;
grant execute on function public.update_season(uuid, text, date, date, date, boolean, integer, text[], integer) to authenticated;
grant execute on function public.group_seasons(uuid, date) to authenticated;
