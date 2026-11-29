-- Baustein 8e-2 (seasons, social): the adjustment window at the start of a stage and the
-- stage recap. The goals and habits modules stay free of season references: the window
-- plugs into their one editing check each (private.can_edit_goal / private.can_edit_habit),
-- as the lock does.
--
-- The window: the first 3 local days (the season's time zone) of every stage from the
-- second on – the stage's start day, +1, +2 (never past the season's end) – in a season
-- that is not cancelled and has not ended, for a participant who is locked (the others are
-- still in their setup and free anyway).
--   * Goals: the owner changes target and minimum of a locked season goal through
--     adjust_season_goal only – start value, period and visibility stay as they are, the
--     new values apply from the stage's start (the weeks and days before keep the old rule;
--     the goal line bends at the stage boundary, see 20261207100000). update_goal, archive,
--     discard, waypoints and unlinking stay refused: can_edit_goal opens only for the goal
--     adjust_season_goal marks for its own transaction (as the admin's correction does).
--     Feed "season_goal_adjusted" once per goal and stage (no values: the card reads the
--     goal masked as for everyone).
--   * Habits: the owner changes the rule of a fixed season habit through save_habit (as in
--     the admin's 24-hour release); archiving stays refused. The change starts on the day it
--     is saved (as every habit change), never before the stage's start. Feed
--     "season_habit_changed" (with the stage) once per habit and stage. The admin's release
--     works as before; a change during both also tells the admin and closes the release.
-- The hourly job adds:
--   * from 7:00 on a window day: "Winter · Etappe 2 · 3 Tage zum Anpassen" to every
--     participant (category seasons, once per season, person and stage:
--     season_notification_log.event 'season_stage_started:<n>')
--   * from 7:00 on the day after a stage ended (catching up for a week): the feed card
--     "season_stage_recap" per participant with a season goal or habit who had started by
--     then (once per person, season and stage; no values – the card reads
--     season_stage_recap). Also for the last stage: the job now also visits seasons that
--     ended in the last 7 days (everything else it does still stops at the season's end).
--
--   private.season_window / season_window_open / season_goal_window
--   private.can_edit_goal, private.can_edit_habit, private.on_season_habit_version (replaced)
--   public.adjust_season_goal
--   public.season_stage_recap, public.season_goal_adjustments
--   public.group_seasons  + window_open_until
--   private.run_season_jobs (replaced)

-- ---------------------------------------------------------------------------
-- The window (no access check: callers check)
-- ---------------------------------------------------------------------------

-- The adjustment window of a season on a day: the stage (2 or later) whose first 3 days
-- include p_today, its start and the window's last day. No row: closed (stage 1, between
-- windows, cancelled, before the start or after the end).
create function private.season_window(p_season_id uuid, p_today date)
returns table (
  stage_number integer,
  starts_on date,
  open_until date
)
language sql
stable
security definer
set search_path = ''
as $$
  select t.stage_number, t.starts_on, least(t.starts_on + 2, t.ends_on)
    from public.seasons s
   cross join lateral private.season_stage_grid(s.starts_on, s.ends_on, s.stage_weeks) t
   where s.id = p_season_id
     and s.cancelled_at is null
     and t.stage_number >= 2
     and p_today between t.starts_on and least(t.starts_on + 2, t.ends_on);
$$;

-- Whether a participant's window is open now (today in the season's time zone; locked).
create function private.season_window_open(p_season_id uuid, p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.seasons s
                  cross join lateral private.season_window(s.id, private.season_today(s.time_zone)) w
                  where s.id = p_season_id)
     and private.season_member_locked(p_season_id, p_user_id);
$$;

-- The open window of a season goal's owner: the season, its group and the stage. No row:
-- not a season goal, or the window is closed for its owner.
create function private.season_goal_window(p_goal_id uuid)
returns table (
  season_id uuid,
  group_id uuid,
  stage_number integer,
  stage_starts_on date
)
language sql
stable
security definer
set search_path = ''
as $$
  select s.id, s.group_id, w.stage_number, w.starts_on
    from public.season_goals sg
    join public.seasons s on s.id = sg.season_id
   cross join lateral private.season_window(s.id, private.season_today(s.time_zone)) w
   where sg.goal_id = p_goal_id
     and private.season_member_locked(sg.season_id, sg.user_id);
$$;

-- ---------------------------------------------------------------------------
-- Goals: the lock with the window (latest definition: 20261201100100_seasons.sql)
-- ---------------------------------------------------------------------------

-- Who may change a goal: its owner while it is not a locked season goal (raises
-- season_goal_locked then); a group admin of the goal's season inside correct_season_goal;
-- the owner inside adjust_season_goal while their window is open (both mark the goal for
-- their own transaction).
create or replace function private.can_edit_goal(p_goal_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_owner uuid;
begin
  select g.user_id into v_owner from public.goals g where g.id = p_goal_id;
  if v_owner is null then
    return false;
  end if;
  if current_setting('app.season_correction', true) = p_goal_id::text
     and exists (select 1 from public.season_goals sg
                   join public.seasons s on s.id = sg.season_id
                  where sg.goal_id = p_goal_id and private.is_group_admin(s.group_id)) then
    return true;
  end if;
  if v_owner <> (select auth.uid()) then
    return false;
  end if;
  if current_setting('app.season_adjustment', true) = p_goal_id::text
     and exists (select 1 from private.season_goal_window(p_goal_id)) then
    return true;
  end if;
  if private.season_goal_locked(p_goal_id) then
    raise exception 'season_goal_locked' using errcode = '42501';
  end if;
  return true;
end;
$$;
revoke all on function private.can_edit_goal(uuid) from public, anon, authenticated;

-- Changes target and minimum of one of my locked season goals while my window is open
-- (raises season_window_closed otherwise). Everything else of the goal stays: update_goal
-- gets its start value, period and visibility unchanged, and the stage's start as the day
-- the new values apply from. Values as update_goal checks them; saving the values valid
-- before the stage again removes the stage's version (undo). Posts "season_goal_adjusted"
-- once per goal and stage (no values in it).
create function public.adjust_season_goal(
  p_goal_id uuid,
  p_min_value numeric,
  p_target_value numeric
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  g public.goals;
  w record;
  v_now public.goal_versions;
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
    return;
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
end;
$$;

-- ---------------------------------------------------------------------------
-- Habits: the lock with the window (latest definitions: 20261203100100_season_habits.sql)
-- ---------------------------------------------------------------------------

-- Who may change a habit's definition: its owner, unless a running season fixes it (raises
-- season_habit_locked then) and neither an admin has opened it for a change nor the
-- owner's adjustment window is open.
create or replace function private.can_edit_habit(p_habit_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from public.habits h
                  where h.id = p_habit_id and h.user_id = (select auth.uid())) then
    return false;
  end if;
  if exists (select 1 from public.season_habits sh
              where sh.habit_id = p_habit_id
                and private.season_habit_link_fixed(sh.season_id, sh.user_id)
                and (sh.edit_open_until is null or sh.edit_open_until <= now())
                and not private.season_window_open(sh.season_id, sh.user_id)) then
    raise exception 'season_habit_locked' using errcode = '42501';
  end if;
  return true;
end;
$$;
revoke all on function private.can_edit_habit(uuid) from public, anon, authenticated;

-- A change of a fixed season habit's rule:
--   * inside the owner's window: never before the stage's start (raises
--     season_habit_change_before_stage); posted once per habit and stage (data.stage);
--   * inside an admin's release (also when both are open): the admin is told and the
--     release closes; outside a window posted as before (without a stage).
create or replace function private.on_season_habit_version()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  v_stage integer;
  v_stage_start date;
  v_released boolean;
begin
  for r in
    select sh.season_id, sh.user_id, sh.edit_opened_by, sh.edit_open_until, s.group_id,
           s.time_zone
      from public.season_habits sh
      join public.seasons s on s.id = sh.season_id
     where sh.habit_id = new.habit_id
       and private.season_habit_link_fixed(sh.season_id, sh.user_id)
  loop
    v_released := coalesce(r.edit_open_until > now(), false);
    v_stage := null;
    v_stage_start := null;
    if private.season_member_locked(r.season_id, r.user_id) then
      select x.stage_number, x.starts_on into v_stage, v_stage_start
        from private.season_window(r.season_id, private.season_today(r.time_zone)) x;
    end if;
    continue when not v_released and v_stage is null;

    if v_stage is not null then
      if new.valid_from < v_stage_start then
        raise exception 'season_habit_change_before_stage' using errcode = '22023';
      end if;
      insert into public.feed_events (group_id, actor_id, type, target_type, target_id, data)
      select r.group_id, r.user_id, 'season_habit_changed', 'season', r.season_id,
             jsonb_build_object('seasonId', r.season_id, 'habitId', new.habit_id,
                                'name', new.name, 'stage', v_stage)
       where not exists (select 1 from public.feed_events e
                          where e.type = 'season_habit_changed' and e.target_id = r.season_id
                            and e.data ->> 'habitId' = new.habit_id::text
                            and e.data ->> 'stage' = v_stage::text)
      on conflict do nothing;
    else
      insert into public.feed_events (group_id, actor_id, type, target_type, target_id, data)
      values (r.group_id, r.user_id, 'season_habit_changed', 'season', r.season_id,
              jsonb_build_object('seasonId', r.season_id, 'habitId', new.habit_id,
                                 'name', new.name));
    end if;

    if v_released then
      if r.edit_opened_by is not null and r.edit_opened_by <> r.user_id then
        insert into public.notifications
          (recipient_id, group_id, category, event, actor_id, target_type, target_id, data)
        values (r.edit_opened_by, r.group_id, 'seasons', 'season_habit_changed', r.user_id,
                'season', r.season_id,
                jsonb_build_object('preview', format('%s · Regel geändert', new.name),
                                   'habitId', new.habit_id));
      end if;
      update public.season_habits sh
         set edit_open_until = null, edit_opened_by = null
       where sh.season_id = r.season_id and sh.habit_id = new.habit_id;
    end if;
  end loop;
  return null;
end;
$$;

-- ---------------------------------------------------------------------------
-- Feed events
-- ---------------------------------------------------------------------------
insert into public.feed_event_types (key, description) values
  ('season_goal_adjusted', 'Someone adjusted a season goal in the window at a stage''s start'),
  ('season_stage_recap', 'A participant''s recap of a stage that ended');

create unique index feed_events_season_goal_adjusted_once
  on public.feed_events (target_id, (data ->> 'stage'))
  where type = 'season_goal_adjusted';
create unique index feed_events_season_habit_changed_stage_once
  on public.feed_events (target_id, (data ->> 'habitId'), (data ->> 'stage'))
  where type = 'season_habit_changed' and data ? 'stage';
create unique index feed_events_season_stage_recap_once
  on public.feed_events (actor_id, target_id, (data ->> 'stage'))
  where type = 'season_stage_recap';

update public.notification_categories
   set description = 'Neue Saison, Erinnerung ans Einrichten, Start, Etappen und Korrekturen deiner Saisonziele.'
 where key = 'seasons';

-- ---------------------------------------------------------------------------
-- The hourly job (latest definition: 20261202100000_season_catch_up_setup.sql)
-- ---------------------------------------------------------------------------

-- The hourly job:
--   * from the start day on until the end, at every run (not gated by 7:00): participants
--     who are not ready but had every required goal before the start are marked ready
--   * from 7:00 in the season's time zone, until the end:
--     - setup open: the setup push to those not reached yet
--     - the day before the start from 18:00: a reminder to participants not ready
--     - the start day: the feed card "Saison gestartet" (once) and a push to the
--       participants – "festgeschrieben" to the ready ones, "richte jetzt ein" to the others
--     - a window day (stages 2 on): "Etappe n beginnt" to every participant who has
--       started, once per stage
--   * from 7:00, up to 7 days after the season's end: the recap card of the latest stage
--     that ended (in the last 7 days), once per participant and stage
-- Returns the number of rows written (ready marks, feed events and notifications).
create or replace function private.run_season_jobs(p_now timestamptz default now())
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  v_local timestamp;
  v_today date;
  v_actor uuid;
  v_count integer := 0;
  v_n integer;
  v_stage integer;
  v_open_until date;
  v_ended_stage integer;
  v_ended_on date;
  v_left integer;
begin
  for s in
    select x.* from public.seasons x
     where x.cancelled_at is null
       and x.ends_on >= (p_now at time zone x.time_zone)::date - 7
     order by x.starts_on, x.id
  loop
    v_local := p_now at time zone s.time_zone;
    v_today := v_local::date;

    if v_today between s.starts_on and s.ends_on then
      update public.season_members m
         set ready_at = p_now
       where m.season_id = s.id and not m.late_entry and m.ready_at is null
         and private.season_member_complete_at_start(s.id, m.user_id);
      get diagnostics v_n = row_count;
      v_count := v_count + v_n;
    end if;

    continue when v_local::time < time '07:00';
    v_actor := coalesce(
      s.created_by,
      (select gm.user_id from public.group_members gm
        where gm.group_id = s.group_id and gm.role = 'admin'
        order by gm.joined_at, gm.user_id limit 1));

    if v_today <= s.ends_on then
      v_count := v_count + private.notify_season_setup(s.id, v_today, v_actor, s.created_by);
    end if;

    if v_today = s.starts_on - 1 and v_local::time >= time '18:00' then
      with due as (
        select m.user_id from public.season_members m
         where m.season_id = s.id and not m.late_entry and m.ready_at is null
           and v_today >= s.setup_opens_on
           and not exists (select 1 from public.season_notification_log l
                            where l.season_id = s.id and l.user_id = m.user_id
                              and l.event = 'season_ready_reminder')
      ),
      sent as (
        insert into public.notifications
          (recipient_id, group_id, category, event, target_type, target_id, data)
        select d.user_id, s.group_id, 'seasons', 'season_ready_reminder', 'season', s.id,
               jsonb_build_object('preview', format('%s · Ziele einrichten und auf Bereit tippen', s.name))
          from due d
        returning recipient_id
      )
      insert into public.season_notification_log (season_id, user_id, event)
      select s.id, recipient_id, 'season_ready_reminder' from sent;
      get diagnostics v_n = row_count;
      v_count := v_count + v_n;
    end if;

    -- From the start day on, not only on it: a missed job run or a season created to start
    -- today still gets its card and push (once: unique index and log).
    if v_today between s.starts_on and s.ends_on and v_actor is not null then
      insert into public.feed_events (group_id, actor_id, type, target_type, target_id, data, occurred_at)
      values (s.group_id, v_actor, 'season_started', 'season', s.id,
              jsonb_build_object('seasonId', s.id), p_now)
      on conflict do nothing;
      get diagnostics v_n = row_count;
      v_count := v_count + v_n;

      with due as (
        select m.user_id, m.ready_at is not null as ready from public.season_members m
         where m.season_id = s.id and not m.late_entry
           and not exists (select 1 from public.season_notification_log l
                            where l.season_id = s.id and l.user_id = m.user_id
                              and l.event = 'season_started')
      ),
      sent as (
        insert into public.notifications
          (recipient_id, group_id, category, event, target_type, target_id, data)
        select d.user_id, s.group_id, 'seasons', 'season_started', 'season', s.id,
               jsonb_build_object('preview',
                 case when d.ready then format('%s · Deine Ziele sind jetzt festgeschrieben', s.name)
                      else format('%s läuft · Richte jetzt deine Ziele ein', s.name) end)
          from due d
        returning recipient_id
      )
      insert into public.season_notification_log (season_id, user_id, event)
      select s.id, recipient_id, 'season_started' from sent;
      get diagnostics v_n = row_count;
      v_count := v_count + v_n;
    end if;

    -- A stage begins (2 on): while its window is open, once per participant and stage.
    v_stage := null;
    v_open_until := null;
    select w.stage_number, w.open_until into v_stage, v_open_until
      from private.season_window(s.id, v_today) w;
    if v_stage is not null then
      v_left := v_open_until - v_today + 1;
      with due as (
        select m.user_id from public.season_members m
         where m.season_id = s.id and m.starts_on <= v_today
           and not exists (select 1 from public.season_notification_log l
                            where l.season_id = s.id and l.user_id = m.user_id
                              and l.event = 'season_stage_started:' || v_stage)
      ),
      sent as (
        insert into public.notifications
          (recipient_id, group_id, category, event, target_type, target_id, data)
        select d.user_id, s.group_id, 'seasons', 'season_stage_started', 'season', s.id,
               jsonb_build_object(
                 'preview', format('%s · Etappe %s · %s', s.name, v_stage,
                                   case when v_left >= 2 then format('%s Tage zum Anpassen', v_left)
                                        else 'nur heute zum Anpassen' end),
                 'stage', v_stage)
          from due d
        returning recipient_id
      )
      insert into public.season_notification_log (season_id, user_id, event)
      select s.id, recipient_id, 'season_stage_started:' || v_stage from sent;
      get diagnostics v_n = row_count;
      v_count := v_count + v_n;
    end if;

    -- The recap of the latest stage that ended (caught up for a week), once per participant
    -- who had started by its end and has a season goal or habit.
    v_ended_stage := null;
    v_ended_on := null;
    select t.stage_number, t.ends_on into v_ended_stage, v_ended_on
      from private.season_stage_grid(s.starts_on, s.ends_on, s.stage_weeks) t
     where t.ends_on < v_today
     order by t.stage_number desc
     limit 1;
    if v_ended_stage is not null and v_today - v_ended_on <= 7 then
      insert into public.feed_events (group_id, actor_id, type, target_type, target_id, data, occurred_at)
      select s.group_id, m.user_id, 'season_stage_recap', 'season', s.id,
             jsonb_build_object('seasonId', s.id, 'stage', v_ended_stage), p_now
        from public.season_members m
       where m.season_id = s.id
         and m.starts_on <= v_ended_on
         and (exists (select 1 from public.season_goals sg
                        join public.goals g on g.id = sg.goal_id
                       where sg.season_id = s.id and sg.user_id = m.user_id
                         and g.archived_at is null)
              or exists (select 1 from public.season_habits sh
                          where sh.season_id = s.id and sh.user_id = m.user_id))
         and not exists (select 1 from public.feed_events e
                          where e.type = 'season_stage_recap' and e.actor_id = m.user_id
                            and e.target_id = s.id
                            and e.data ->> 'stage' = v_ended_stage::text)
       order by m.added_at, m.user_id
      on conflict do nothing;
      get diagnostics v_n = row_count;
      v_count := v_count + v_n;
    end if;
  end loop;
  return v_count;
end;
$$;

-- ---------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------

-- A participant's recap of a stage (members of the season's group and the super admin, as
-- the other season reads; nothing otherwise, nothing for someone not taking part, nothing
-- for a stage they had not started by its end). The stage counts from the participant's own
-- start. p_time_zone: the viewer's, as for the other figures.
--   kind 'goal': one row per season goal (not archived) the viewer may see (as goal_progress)
--     level goals: value = the value at the stage's end (goal_figures on that day),
--       stage_target = the goal line on that day; reached = value at or beyond it in the
--       goal's direction (null: no value yet)
--     trainings: the finished weeks ending in the stage (pauses left out): weeks_counted,
--       weeks_met (weekly target reached); reached = every one of them met (null: none);
--       stage_target = the weekly target valid at the stage's end
--     status: the goal's status at the stage's end (as goal_progress on that day)
--     values_hidden: as goal_progress – value and stage_target are then null (weight not
--       shared in kg, body measurements); reached and status stay
--   kind 'habits': one row when the participant has season habits – habit_count and the
--     mean quota of the habits over the stage (null: nothing counted)
create function public.season_stage_recap(
  p_season_id uuid,
  p_user_id uuid,
  p_stage integer,
  p_time_zone text default 'Europe/Berlin'
)
returns table (
  kind text,
  goal_id uuid,
  metric text,
  metric_label text,
  reference_label text,
  unit text,
  reps integer,
  values_hidden boolean,
  stage_target numeric,
  value numeric,
  reached boolean,
  status text,
  weeks_counted integer,
  weeks_met integer,
  habit_count integer,
  habit_quota_pct numeric
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  s public.seasons;
  m public.season_members;
  t record;
  v_from date;
  v_to date;
begin
  select * into s from public.seasons x
   where x.id = p_season_id
     and (private.is_group_member(x.group_id) or private.is_super_admin());
  if not found then
    return;
  end if;
  select * into m from public.season_members x
   where x.season_id = p_season_id and x.user_id = p_user_id;
  if not found then
    return;
  end if;
  select g.starts_on, g.ends_on into t
    from private.season_stage_grid(s.starts_on, s.ends_on, s.stage_weeks) g
   where g.stage_number = p_stage;
  if t.starts_on is null then
    return;
  end if;
  v_from := greatest(t.starts_on, m.starts_on);
  v_to := t.ends_on;
  if v_from > v_to then
    return;
  end if;

  return query
    with mine as (
      select g.*, private.goal_values_hidden(g.user_id, g.metric) as hidden
        from public.season_goals sg
        join public.goals g on g.id = sg.goal_id
       where sg.season_id = p_season_id and sg.user_id = p_user_id
         and g.archived_at is null
         and private.can_view_goal(g.user_id, g.visibility, g.archived_at)
    ),
    judged as (
      select g.id, g.metric, g.hidden, g.reps, g.exercise_id, g.measurement_kind, g.created_at,
             gm.label, gm.kind as metric_kind, gm.sort,
             f.current_value, f.status,
             private.goal_line_value((select x from public.goals x where x.id = g.id), v_to) as line,
             sign((private.goal_version_at(g.id, v_to)).target_value - g.start_value) as dir,
             (private.goal_version_at(g.id, v_to)).target_value as week_target,
             w.counted, w.met
        from mine g
        join public.goal_metrics gm on gm.key = g.metric
       cross join lateral private.goal_figures(
         (select x from public.goals x where x.id = g.id),
         case when g.metric = 'trainings_per_week' then v_to + 1 else v_to end,
         p_time_zone) f
        left join lateral (
          select count(*)::integer as counted,
                 count(*) filter (where tw.state = 'target_reached')::integer as met
            from private.goal_training_weeks((select x from public.goals x where x.id = g.id),
                                             v_to + 1, p_time_zone) tw
           where g.metric = 'trainings_per_week'
             and tw.finished and tw.state <> 'paused'
             and tw.week_end between v_from and v_to
        ) w on g.metric = 'trainings_per_week'
    ),
    rows as (
      select 'goal'::text as row_kind, j.id as row_goal, j.metric as row_metric,
             j.label as row_label, coalesce(e.name, k.label) as row_reference,
             private.goal_unit(j.metric, j.exercise_id, j.measurement_kind) as row_unit,
             j.reps::integer as row_reps, j.hidden as row_hidden,
             case when j.hidden then null
                  when j.metric = 'trainings_per_week' then j.week_target
                  when j.metric_kind = 'level' then j.line end as row_target,
             case when j.hidden or j.metric_kind <> 'level' then null
                  else j.current_value end as row_value,
             case when j.metric = 'trainings_per_week' then
                    case when j.counted > 0 then j.met = j.counted end
                  when j.metric_kind = 'level' and j.current_value is not null and j.dir <> 0 then
                    (j.current_value - j.line) * j.dir >= 0
             end as row_reached,
             j.status as row_status, j.counted as row_counted, j.met as row_met,
             null::integer as row_habits, null::numeric as row_quota,
             j.sort::integer as sort_1, j.created_at as sort_2
        from judged j
        left join public.exercises e on e.id = j.exercise_id
        left join public.body_measurement_kinds k on k.key = j.measurement_kind
      union all
      select 'habits'::text, null::uuid, null::text, null::text, null::text, null::text,
             null::integer, false, null::numeric, null::numeric, null::boolean, null::text,
             null::integer, null::integer, h.n, h.quota, 32767, null::timestamptz
        from (
          select count(*)::integer as n, round(avg(q.quota_pct), 1) as quota
            from public.season_habits sh
            left join lateral private.goal_habit_quota(
              sh.user_id, sh.habit_id, v_from, v_to, v_to + 1, p_time_zone) q on true
           where sh.season_id = p_season_id and sh.user_id = p_user_id
        ) h
       where h.n > 0
    )
    select r.row_kind, r.row_goal, r.row_metric, r.row_label, r.row_reference, r.row_unit,
           r.row_reps, r.row_hidden, r.row_target, r.row_value, r.row_reached, r.row_status,
           r.row_counted, r.row_met, r.row_habits, r.row_quota
      from rows r
     order by r.sort_1, r.sort_2, r.row_goal;
end;
$$;

-- When participants' level season goals changed their rule after the goal's start (a new
-- version: an adjustment in a window, or an admin's correction from a later day) – the day
-- the person's progress line in the overview bends or jumps. Members of the season's group
-- and the super admin; season goals are shared, so no values are involved.
create function public.season_goal_adjustments(p_season_id uuid)
returns table (
  user_id uuid,
  goal_id uuid,
  on_date date
)
language sql
stable
security definer
set search_path = ''
as $$
  select sg.user_id, sg.goal_id, v.valid_from
    from public.seasons s
    join public.season_goals sg on sg.season_id = s.id
    join public.goals g on g.id = sg.goal_id and g.archived_at is null
    join public.goal_metrics gm on gm.key = g.metric and gm.kind = 'level'
    join public.goal_versions v on v.goal_id = g.id
   where s.id = p_season_id
     and (private.is_group_member(s.group_id) or private.is_super_admin())
     and v.valid_from > g.starts_on
     and v.valid_from <= g.ends_on
   order by sg.user_id, v.valid_from, sg.goal_id;
$$;

-- ---------------------------------------------------------------------------
-- group_seasons with the window (body as in 20261207100100_season_stages.sql plus the last
-- column)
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
--   window_open_until: while my adjustment window is open on p_today (I am locked), its
--     last day; null otherwise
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
  stage_ends_on date,
  window_open_until date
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
         cur.ends_on,
         case when me.user_id is not null and private.season_member_locked(s.id, me.user_id)
              then (select w.open_until from private.season_window(s.id, p_today) w) end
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

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------
revoke all on function private.season_window(uuid, date) from public, anon, authenticated;
revoke all on function private.season_window_open(uuid, uuid) from public, anon, authenticated;
revoke all on function private.season_goal_window(uuid) from public, anon, authenticated;
revoke all on function private.on_season_habit_version() from public, anon, authenticated;
revoke all on function private.run_season_jobs(timestamptz) from public, anon, authenticated;
revoke all on function public.adjust_season_goal(uuid, numeric, numeric) from public, anon;
revoke all on function public.season_stage_recap(uuid, uuid, integer, text) from public, anon;
revoke all on function public.season_goal_adjustments(uuid) from public, anon;
revoke all on function public.group_seasons(uuid, date) from public, anon;
grant execute on function public.adjust_season_goal(uuid, numeric, numeric) to authenticated;
grant execute on function public.season_stage_recap(uuid, uuid, integer, text) to authenticated;
grant execute on function public.season_goal_adjustments(uuid) to authenticated;
grant execute on function public.group_seasons(uuid, date) to authenticated;
