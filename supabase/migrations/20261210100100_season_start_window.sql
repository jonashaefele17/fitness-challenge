-- Seasons: a start window. The first 3 days of a season (start day included, at most up to
-- its end) stay open like the setup: participants change their season goals (start value
-- included), add or remove goals and habits and take "Bereit" back. From day 4 the lock
-- holds as before (started AND ready, or complete at the start).
--
-- Why: the first day is when people weigh in and take their first Zwischenstand; start
-- values typed in before that are guesses. The same 3 days as the adjustment window of the
-- later stages (private.season_window), so every stage begins with open days – only that
-- the first one is still "setup": no feed card for a change, the start value is open too.
--
-- Late entrants as before (locked once ready). A season that is over locks everyone.
-- Everything that reads the lock follows: link / unlink, set_season_ready,
-- private.can_edit_goal, private.can_edit_habit, the admin correction (needs a locked goal,
-- so it starts on day 4) and the adjustment window (stage 2 on, locked participants).
create or replace function private.season_member_locked(p_season_id uuid, p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select s.cancelled_at is null
            and (private.season_today(s.time_zone) > s.ends_on
                 or case when m.late_entry then m.ready_at is not null
                         -- Day 4 on: after the start window (start day + 2).
                         else private.season_today(s.time_zone) > least(s.starts_on + 2, s.ends_on)
                              and (m.ready_at is not null
                                   or private.season_member_complete_at_start(s.id, m.user_id))
                    end)
       from public.seasons s
       join public.season_members m on m.season_id = s.id
      where s.id = p_season_id and m.user_id = p_user_id),
    false);
$$;

-- The hourly job, unchanged except for the start push to the ready ones: their goals are
-- no longer locked at the start, so it names the last day of the start window instead of
-- "festgeschrieben".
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
                 case when d.ready
                        then format('%s läuft · Ziele bis %s noch änderbar', s.name,
                                    to_char(least(s.starts_on + 2, s.ends_on), 'DD.MM.'))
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
