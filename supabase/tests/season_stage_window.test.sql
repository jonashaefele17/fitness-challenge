-- The adjustment window (8e-2, seasons, social): closed in stage 1, open on the first 3
-- days of stage 2, closed on day 4, closed for cancelled and ended seasons; inside it the
-- owner changes target and minimum of a locked season goal (from the stage's start, no jump
-- in the line, everything else still refused, one feed event per goal and stage, no values
-- in it) and the rule of a season habit (archiving refused, one feed event per habit and
-- stage); outside it everything as before (the admin's release too); the hourly job's
-- stage-start push (from 7:00, once per person and stage, not in stage 1) and the recap
-- card (the day after a stage, once per participant, also for the last stage, nothing for
-- cancelled seasons); the days the overview marks.
--   Group A: a1 (admin, participant without goals) · a2 (participant) · a3 (member, not
--   taking part) · Group B: b
-- Season "Winter": 4-week stages, it ends 139 days after today (stage 6 is the last). Its
-- start is moved around today as the database owner (tests.place); the window uses the
-- season's today, the job takes its moment.

begin;
create extension if not exists pgtap with schema extensions;

select plan(55);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'a1@test.local'),
  ('22222222-2222-4222-8222-222222222222', 'a2@test.local'),
  ('33333333-3333-4333-8333-333333333333', 'a3@test.local'),
  ('55555555-5555-4555-8555-555555555555', 'b@test.local');
insert into public.profiles (id, display_name, color) values
  ('11111111-1111-4111-8111-111111111111', 'A1', 'person-1'),
  ('22222222-2222-4222-8222-222222222222', 'A2', 'person-2'),
  ('33333333-3333-4333-8333-333333333333', 'A3', 'person-3'),
  ('55555555-5555-4555-8555-555555555555', 'B', 'person-5');
insert into public.groups (id, name) values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'A'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'B');
insert into public.group_members (group_id, user_id, role) values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '11111111-1111-4111-8111-111111111111', 'admin'),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '22222222-2222-4222-8222-222222222222', 'member'),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '33333333-3333-4333-8333-333333333333', 'member'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', '55555555-5555-4555-8555-555555555555', 'admin');

create schema tests;
grant usage on schema tests to authenticated;
create function tests.today() returns date language sql stable as $$
  select (now() at time zone 'Europe/Berlin')::date
$$;
create function tests.login(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims',
    json_build_object('sub', p_user, 'role', 'authenticated')::text, true)
$$;
-- A moment in Berlin time.
create function tests.at(p_day date, p_time time) returns timestamptz language sql stable as $$
  select (p_day + p_time) at time zone 'Europe/Berlin'
$$;
grant execute on all functions in schema tests to authenticated;
-- Moves the season's start (and its participants, their goals and goal versions with it);
-- the end stays. Owner only.
create function tests.place(p_start date) returns void language plpgsql as $$
declare
  v_delta integer;
begin
  select p_start - s.starts_on into v_delta from public.seasons s
   where s.id = '5e000000-0000-4000-8000-000000000001';
  update public.seasons
     set setup_opens_on = setup_opens_on + v_delta, starts_on = p_start
   where id = '5e000000-0000-4000-8000-000000000001';
  update public.season_members set starts_on = starts_on + v_delta
   where season_id = '5e000000-0000-4000-8000-000000000001';
  update public.goals g set starts_on = g.starts_on + v_delta
    from public.season_goals sg
   where sg.goal_id = g.id and sg.season_id = '5e000000-0000-4000-8000-000000000001';
  update public.goal_versions v set valid_from = v.valid_from + v_delta
    from public.season_goals sg
   where sg.goal_id = v.goal_id and sg.season_id = '5e000000-0000-4000-8000-000000000001';
end;
$$;

-- The season, written directly (the setup is tested elsewhere): stage 1 ends today, so
-- today is its last day; a1 and a2 take part and are ready.
insert into public.seasons (id, group_id, name, setup_opens_on, starts_on, ends_on, stage_weeks,
                            created_by)
values ('5e000000-0000-4000-8000-000000000001', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'Winter', tests.today() - 30, tests.today() - 27, tests.today() + 139, 4,
        '11111111-1111-4111-8111-111111111111');
insert into public.season_members (season_id, user_id, starts_on, ready_at, added_at) values
  ('5e000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111',
   tests.today() - 27, now() - interval '30 days', now() - interval '31 days'),
  ('5e000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222',
   tests.today() - 27, now() - interval '30 days', now() - interval '30 days');
-- a2: weight 85 → 80 kg and trainings 3 a week (minimum 2), both season goals.
insert into public.goals (id, user_id, metric, starts_on, ends_on, start_value, visibility) values
  ('90000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222',
   'body_weight', tests.today() - 27, tests.today() + 139, 85, 'shared'),
  ('90000000-0000-4000-8000-000000000002', '22222222-2222-4222-8222-222222222222',
   'trainings_per_week', tests.today() - 27, tests.today() + 139, null, 'shared');
insert into public.goal_versions (goal_id, valid_from, min_value, target_value) values
  ('90000000-0000-4000-8000-000000000001', tests.today() - 27, null, 80),
  ('90000000-0000-4000-8000-000000000002', tests.today() - 27, 2, 3);
insert into public.season_goals (season_id, user_id, goal_id) values
  ('5e000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222',
   '90000000-0000-4000-8000-000000000001'),
  ('5e000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222',
   '90000000-0000-4000-8000-000000000002');
-- a2's season habit.
insert into public.habits (id, user_id) values
  ('ab000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222');
insert into public.habit_versions (habit_id, valid_from, name, input_type, frequency, time_of_day, source)
values ('ab000000-0000-4000-8000-000000000001', tests.today() - 60, 'Schlaf', 'yes_no', 'daily',
        'evening', 'manual');
insert into public.season_habits (season_id, user_id, habit_id) values
  ('5e000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222',
   'ab000000-0000-4000-8000-000000000001');

-- ---------------------------------------------------------------------------
-- When the window is open
-- ---------------------------------------------------------------------------
select is(
  (select count(*)::integer from private.season_window('5e000000-0000-4000-8000-000000000001',
     tests.today())), 0,
  'stage 1 (its last day): closed');
select results_eq(
  $$select stage_number, starts_on - tests.today(), open_until - tests.today()
      from private.season_window('5e000000-0000-4000-8000-000000000001', tests.today() + 1)$$,
  $$values (2, 1, 3)$$,
  'day 1 of stage 2: open until its third day');
select is(
  (select count(*)::integer from private.season_window('5e000000-0000-4000-8000-000000000001',
     tests.today() + 3)), 1,
  'day 3 of stage 2: still open');
select is(
  (select count(*)::integer from private.season_window('5e000000-0000-4000-8000-000000000001',
     tests.today() + 4)), 0,
  'day 4 of stage 2: closed');
select is(
  (select count(*)::integer from private.season_window('5e000000-0000-4000-8000-000000000001',
     tests.today() + 140)), 0,
  'after the end: closed');

set local role authenticated;
select tests.login('22222222-2222-4222-8222-222222222222');
select is(
  (select window_open_until from public.group_seasons('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
     tests.today())), null::date,
  'group_seasons: no window in stage 1');
select throws_ok(
  $$select public.adjust_season_goal('90000000-0000-4000-8000-000000000001', null, 79)$$,
  '22023', 'season_window_closed', 'stage 1: a locked season goal cannot be adjusted');
select throws_ok(
  $$select public.save_habit('ab000000-0000-4000-8000-000000000001', null, tests.today(),
      '{"name":"Schlaf 7 h"}')$$,
  '42501', 'season_habit_locked', 'nor the rule of a season habit');

-- Today is day 1 of stage 2.
reset role;
select tests.place(tests.today() - 28);
set local role authenticated;
select tests.login('22222222-2222-4222-8222-222222222222');
select is(
  (select window_open_until - tests.today()
     from public.group_seasons('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', tests.today())), 2,
  'group_seasons: my window is open for today and two more days');
select tests.login('33333333-3333-4333-8333-333333333333');
select is(
  (select window_open_until from public.group_seasons('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
     tests.today())), null::date,
  'not for someone who does not take part');

-- ---------------------------------------------------------------------------
-- Goals in the window
-- ---------------------------------------------------------------------------
select tests.login('11111111-1111-4111-8111-111111111111');
select throws_ok(
  $$select public.adjust_season_goal('90000000-0000-4000-8000-000000000001', null, 79)$$,
  '42501', 'goal_not_found', 'another participant (the admin too) cannot adjust my goal');

select tests.login('22222222-2222-4222-8222-222222222222');
select lives_ok(
  $$select public.adjust_season_goal('90000000-0000-4000-8000-000000000001', 81, 79)$$,
  'in the window I change target and minimum of my weight goal');
select results_eq(
  $$select valid_from - tests.today(), min_value, target_value from public.goal_versions
     where goal_id = '90000000-0000-4000-8000-000000000001' order by valid_from$$,
  $$values (-28, null::numeric, 80.00::numeric), (0, 81.00, 79.00)$$,
  'the new values apply from the stage''s start; stage 1 keeps the old ones');
select results_eq(
  $$select on_date - tests.today(), value, target_change, target_before, target_after
      from public.goal_line('90000000-0000-4000-8000-000000000001')$$,
  $$values (-28, 85.00::numeric, false, null::numeric, null::numeric),
           (0, 84.16, true, 80.00, 79.00),
           (139, 79.00, false, null, null)$$,
  'the line bends at the stage''s start where the old line stood (85 − 5 · 28/167) – no jump');
select results_eq(
  $$select start_value, starts_on - tests.today(), ends_on - tests.today(), visibility
      from public.goals where id = '90000000-0000-4000-8000-000000000001'$$,
  $$values (85.00::numeric, -28, 139, 'shared'::text)$$,
  'start value, period and visibility stay');

select lives_ok(
  $$select public.adjust_season_goal('90000000-0000-4000-8000-000000000002', 3, 4)$$,
  'the trainings goal too');
select results_eq(
  $$select target_value from public.goal_history('90000000-0000-4000-8000-000000000002',
      tests.today() + 14, 'Europe/Berlin')
     where on_date = date_trunc('week', (tests.today() - 14)::timestamp)::date
        or on_date = date_trunc('week', (tests.today() + 7)::timestamp)::date
     order by on_date$$,
  $$values (3::numeric), (4::numeric)$$,
  'a week of stage 1 is judged by the old weekly target, a week of stage 2 by the new one');

select throws_ok(
  $$select public.adjust_season_goal('90000000-0000-4000-8000-000000000001', 78, 79)$$,
  '22023', 'min_not_between_start_and_target', 'the values are checked as always');
select throws_ok(
  format($$select public.update_goal('90000000-0000-4000-8000-000000000001', '%s', '%s', 86, 81, 79,
      'shared', '%s')$$, tests.today() - 28, tests.today() + 139, tests.today()),
  '42501', 'season_goal_locked', 'in the window the start value still cannot change (update_goal)');
select throws_ok(
  $$select public.archive_goal('90000000-0000-4000-8000-000000000001', true)$$,
  '42501', 'season_goal_locked', 'nor can the goal be archived');
select throws_ok(
  $$select public.discard_goal('90000000-0000-4000-8000-000000000001')$$,
  '42501', 'season_goal_locked', 'nor discarded');
select throws_ok(
  $$select public.unlink_season_goal('5e000000-0000-4000-8000-000000000001',
      '90000000-0000-4000-8000-000000000001')$$,
  '22023', 'season_goals_locked', 'nor taken out of the season');
select throws_ok(
  format($$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "%s", "value": 83}]')$$, tests.today() + 20),
  '42501', 'season_goal_locked', 'nor its waypoints set (8e-3)');
select is(current_setting('app.season_adjustment', true), '',
  'the adjustment mark does not outlive the adjustment');

select lives_ok(
  $$select public.adjust_season_goal('90000000-0000-4000-8000-000000000001', 81, 78)$$,
  'a second change in the same window');
select results_eq(
  $$select actor_id, target_type, data from public.feed_events
     where type = 'season_goal_adjusted' order by target_id$$,
  $$values ('22222222-2222-4222-8222-222222222222'::uuid, 'goal'::text,
            '{"seasonId": "5e000000-0000-4000-8000-000000000001", "metric": "body_weight", "stage": 2}'::jsonb),
           ('22222222-2222-4222-8222-222222222222'::uuid, 'goal'::text,
            '{"seasonId": "5e000000-0000-4000-8000-000000000001", "metric": "trainings_per_week", "stage": 2}'::jsonb)$$,
  'one feed event per goal and stage – also after two changes – without values');
select is(
  (select fd.kind from public.feed_events fe join public.feed_days fd on fd.id = fe.feed_day_id
    where fe.type = 'season_goal_adjusted' limit 1), 'season',
  'on the person''s season card');

-- What the overview marks.
select tests.login('33333333-3333-4333-8333-333333333333');
select results_eq(
  $$select user_id, goal_id, on_date - tests.today()
      from public.season_goal_adjustments('5e000000-0000-4000-8000-000000000001')$$,
  $$values ('22222222-2222-4222-8222-222222222222'::uuid,
            '90000000-0000-4000-8000-000000000001'::uuid, 0)$$,
  'the overview marks the day a level goal''s line bends (not the trainings goal)');
select tests.login('55555555-5555-4555-8555-555555555555');
select is(
  (select count(*)::integer from public.season_goal_adjustments('5e000000-0000-4000-8000-000000000001')),
  0, 'group B gets nothing');

-- Undo: the values of stage 1 again remove the stage's version (the feed event stays).
select tests.login('22222222-2222-4222-8222-222222222222');
select public.adjust_season_goal('90000000-0000-4000-8000-000000000001', null, 80);
select results_eq(
  $$select count(*)::integer, (select count(*)::integer from public.feed_events
                                 where type = 'season_goal_adjusted')
      from public.goal_versions where goal_id = '90000000-0000-4000-8000-000000000001'$$,
  $$values (1, 2)$$,
  'undo: one version again, the feed event stays');

-- ---------------------------------------------------------------------------
-- Habits in the window
-- ---------------------------------------------------------------------------
select lives_ok(
  $$select public.save_habit('ab000000-0000-4000-8000-000000000001', null, tests.today(),
      '{"name":"Schlaf 7 h"}')$$,
  'in the window I change the rule of my season habit');
select lives_ok(
  $$select public.save_habit('ab000000-0000-4000-8000-000000000001', null, tests.today(),
      '{"name":"Schlaf 7,5 h"}')$$,
  'and again');
select results_eq(
  $$select actor_id, target_id, data ->> 'habitId', data ->> 'name', data ->> 'stage'
      from public.feed_events where type = 'season_habit_changed'$$,
  $$values ('22222222-2222-4222-8222-222222222222'::uuid,
            '5e000000-0000-4000-8000-000000000001'::uuid,
            'ab000000-0000-4000-8000-000000000001'::text, 'Schlaf 7 h'::text, '2'::text)$$,
  'one feed event per habit and stage, with the stage');
select throws_ok(
  $$select public.save_habit('ab000000-0000-4000-8000-000000000001', null, tests.today() - 1,
      '{"name":"Rückwirkend"}')$$,
  '22023', 'season_habit_change_before_stage', 'a change cannot reach before the stage');
select throws_ok(
  $$select public.archive_habit('ab000000-0000-4000-8000-000000000001', true)$$,
  '42501', 'season_habit_locked', 'archiving stays refused in the window');

-- Day 3 of stage 2: still open; day 4: closed.
reset role;
select tests.place(tests.today() - 30);
set local role authenticated;
select tests.login('22222222-2222-4222-8222-222222222222');
select lives_ok(
  $$select public.adjust_season_goal('90000000-0000-4000-8000-000000000001', null, 79)$$,
  'day 3: still open');
reset role;
select tests.place(tests.today() - 31);
set local role authenticated;
select tests.login('22222222-2222-4222-8222-222222222222');
select throws_ok(
  $$select public.adjust_season_goal('90000000-0000-4000-8000-000000000001', null, 78)$$,
  '22023', 'season_window_closed', 'day 4: closed for goals');
select throws_ok(
  $$select public.save_habit('ab000000-0000-4000-8000-000000000001', null, tests.today(),
      '{"name":"Schlaf 8 h"}')$$,
  '42501', 'season_habit_locked', 'and for habits');

-- Outside the window the admin's release works as before.
select tests.login('11111111-1111-4111-8111-111111111111');
select public.open_season_habit_edit('5e000000-0000-4000-8000-000000000001',
  'ab000000-0000-4000-8000-000000000001');
select tests.login('22222222-2222-4222-8222-222222222222');
select lives_ok(
  $$select public.save_habit('ab000000-0000-4000-8000-000000000001', null, tests.today(),
      '{"name":"Schlaf 8 h"}')$$,
  'outside the window the admin''s release allows one change');
select results_eq(
  $$select data ->> 'name', data ? 'stage' from public.feed_events
     where type = 'season_habit_changed' order by created_at, data ->> 'name'$$,
  $$values ('Schlaf 7 h'::text, true), ('Schlaf 8 h', false)$$,
  'posted as before, without a stage');
select throws_ok(
  $$select public.save_habit('ab000000-0000-4000-8000-000000000001', null, tests.today(),
      '{"name":"Noch mal"}')$$,
  '42501', 'season_habit_locked', 'and closed again');
select tests.login('11111111-1111-4111-8111-111111111111');
select is(
  (select count(*)::integer from public.notifications where event = 'season_habit_changed'), 1,
  'the admin is told about it');

-- ---------------------------------------------------------------------------
-- The hourly job (moments; the season starts 28 days before today again)
-- ---------------------------------------------------------------------------
reset role;
select tests.place(tests.today() - 28);
select private.run_season_jobs(tests.at(tests.today() - 10, '09:00'));
select is(
  (select count(*)::integer from public.notifications where event = 'season_stage_started')
  + (select count(*)::integer from public.feed_events where type = 'season_stage_recap'), 0,
  'in stage 1 no stage push and no recap');
select private.run_season_jobs(tests.at(tests.today(), '06:59'));
select is(
  (select count(*)::integer from public.notifications where event = 'season_stage_started'), 0,
  'not before 7:00 on the first day of stage 2');
select private.run_season_jobs(tests.at(tests.today(), '07:05'));
select private.run_season_jobs(tests.at(tests.today(), '08:05'));
select private.run_season_jobs(tests.at(tests.today() + 1, '09:00'));
select results_eq(
  $$select recipient_id, category, target_type, target_id, data ->> 'preview', data ->> 'stage'
      from public.notifications where event = 'season_stage_started' order by recipient_id$$,
  $$values ('11111111-1111-4111-8111-111111111111'::uuid, 'seasons'::text, 'season'::text,
            '5e000000-0000-4000-8000-000000000001'::uuid,
            'Winter · Etappe 2 · 3 Tage zum Anpassen'::text, '2'::text),
           ('22222222-2222-4222-8222-222222222222'::uuid, 'seasons'::text, 'season'::text,
            '5e000000-0000-4000-8000-000000000001'::uuid,
            'Winter · Etappe 2 · 3 Tage zum Anpassen'::text, '2'::text)$$,
  'from 7:00 on the first day of stage 2: once to every participant');
select results_eq(
  $$select event from public.season_notification_log where event like 'season_stage%'
     order by user_id$$,
  $$values ('season_stage_started:2'::text), ('season_stage_started:2'::text)$$,
  'logged per person and stage');
select results_eq(
  $$select fe.actor_id, fe.target_type, fe.target_id, fe.data, fd.kind
      from public.feed_events fe join public.feed_days fd on fd.id = fe.feed_day_id
     where fe.type = 'season_stage_recap'$$,
  $$values ('22222222-2222-4222-8222-222222222222'::uuid, 'season'::text,
            '5e000000-0000-4000-8000-000000000001'::uuid,
            '{"seasonId": "5e000000-0000-4000-8000-000000000001", "stage": 1}'::jsonb,
            'season'::text)$$,
  'the day after stage 1: a recap card once, for the participant with season goals (a1 has none)');

select private.run_season_jobs(tests.at(tests.today() + 28, '07:30'));
select is(
  (select count(*)::integer from public.notifications
    where event = 'season_stage_started' and data ->> 'stage' = '3'), 2,
  'stage 3 begins: the push again, once per person');
select results_eq(
  $$select data ->> 'stage' from public.feed_events where type = 'season_stage_recap'
     order by (data ->> 'stage')$$,
  $$values ('1'::text), ('2'::text)$$,
  'and the recap of stage 2');

-- The last stage (stage 6, ending with the season): its recap the day after the end.
select private.run_season_jobs(tests.at(tests.today() + 139, '20:00'));
select is(
  (select count(*)::integer from public.feed_events
    where type = 'season_stage_recap' and data ->> 'stage' = '6'), 0,
  'not on the last day itself');
select private.run_season_jobs(tests.at(tests.today() + 140, '07:10'));
select private.run_season_jobs(tests.at(tests.today() + 141, '07:10'));
select is(
  (select count(*)::integer from public.feed_events
    where type = 'season_stage_recap' and data ->> 'stage' = '6'), 1,
  'the last stage''s recap goes out once after the season''s end');
select is(
  (select count(*)::integer from public.feed_events where type = 'season_started'), 1,
  'after the end nothing else (the start card stays the one)');

-- Cancelled: no window, no push, no recap.
update public.seasons set cancelled_at = now() where id = '5e000000-0000-4000-8000-000000000001';
select is(
  (select count(*)::integer from private.season_window('5e000000-0000-4000-8000-000000000001',
     tests.today() + 56)), 0,
  'a cancelled season has no window');
select private.run_season_jobs(tests.at(tests.today() + 56, '08:00'));
select is(
  (select count(*)::integer from public.notifications
    where event = 'season_stage_started' and data ->> 'stage' = '4')
  + (select count(*)::integer from public.feed_events
      where type = 'season_stage_recap' and data ->> 'stage' = '3'), 0,
  'nor a push or a recap');

select ok(
  not has_function_privilege('authenticated', 'private.season_window(uuid, date)', 'execute')
  and not has_function_privilege('anon', 'public.adjust_season_goal(uuid, numeric, numeric, boolean)', 'execute')
  and not has_function_privilege('anon', 'public.season_goal_adjustments(uuid)', 'execute'),
  'the helpers are internal; anon calls nothing');

select * from finish();
rollback;
