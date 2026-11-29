-- Own stage targets (8e-3, seasons, social): waypoints of a level season goal on the last
-- days of stages. In the setup through set_goal_waypoints (no feed event); waypoints follow
-- the goal (update_goal prunes what no longer fits, a changed grid before the start removes
-- what is no longer a stage's last day); once locked refused outside the window; inside it
-- through adjust_season_goal_waypoints only for the stage ends from the current stage on
-- (the past pinned, past waypoints kept), plain set_goal_waypoints still refused; a target
-- change re-splits (default) or keeps what still fits; one feed event per goal and stage
-- across target and waypoint changes; nobody else touches my goal; group B gets nothing.
--   Group A: a1 (admin, participant without goals) · a2 (participant) · Group B: b
-- Season "Winter": 168 days in six stages of 4 weeks. It starts in a week (the setup), then
-- it is moved (tests.place) so that today is the last day of stage 1, then the first day of
-- stage 2 (the window).
-- a2: g1 weight 85 → 80 kg, g2 waist 85 → 80 cm (the same numbers: g1 keeps, g2 re-splits).

begin;
create extension if not exists pgtap with schema extensions;

select plan(38);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'a1@test.local'),
  ('22222222-2222-4222-8222-222222222222', 'a2@test.local'),
  ('55555555-5555-4555-8555-555555555555', 'b@test.local');
insert into public.profiles (id, display_name, color) values
  ('11111111-1111-4111-8111-111111111111', 'A1', 'person-1'),
  ('22222222-2222-4222-8222-222222222222', 'A2', 'person-2'),
  ('55555555-5555-4555-8555-555555555555', 'B', 'person-5');
insert into public.groups (id, name) values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'A'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'B');
insert into public.group_members (group_id, user_id, role) values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '11111111-1111-4111-8111-111111111111', 'admin'),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '22222222-2222-4222-8222-222222222222', 'member'),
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
-- The line of a goal on a day, relative to today (the private function).
create function tests.line(p_goal uuid, p_days integer) returns numeric
language sql stable security definer as $$
  select private.goal_line_value(g, tests.today() + p_days) from public.goals g where g.id = p_goal
$$;
-- A goal's waypoints as (days from today, value).
create function tests.points(p_goal uuid) returns table (d integer, v numeric)
language sql stable security definer as $$
  select w.on_date - tests.today(), w.value from public.goal_waypoints w
   where w.goal_id = p_goal order by w.on_date
$$;
grant execute on all functions in schema tests to authenticated;
-- Moves the whole season (start, end, setup) to start on p_start, with its participants,
-- their goals, versions and waypoints. Owner only.
create function tests.place(p_start date) returns void language plpgsql as $$
declare
  v_delta integer;
begin
  select p_start - s.starts_on into v_delta from public.seasons s
   where s.id = '5e000000-0000-4000-8000-000000000001';
  update public.seasons
     set setup_opens_on = setup_opens_on + v_delta, starts_on = p_start,
         ends_on = ends_on + v_delta
   where id = '5e000000-0000-4000-8000-000000000001';
  update public.season_members set starts_on = starts_on + v_delta
   where season_id = '5e000000-0000-4000-8000-000000000001';
  update public.goals g set starts_on = g.starts_on + v_delta, ends_on = g.ends_on + v_delta
    from public.season_goals sg
   where sg.goal_id = g.id and sg.season_id = '5e000000-0000-4000-8000-000000000001';
  update public.goal_versions v set valid_from = v.valid_from + v_delta
    from public.season_goals sg
   where sg.goal_id = v.goal_id and sg.season_id = '5e000000-0000-4000-8000-000000000001';
  update public.goal_waypoints w set on_date = w.on_date + v_delta
    from public.season_goals sg
   where sg.goal_id = w.goal_id and sg.season_id = '5e000000-0000-4000-8000-000000000001';
end;
$$;

-- The season in a week: stage ends at +34, +62, +90, +118, +146, +174 (the end).
insert into public.seasons (id, group_id, name, setup_opens_on, starts_on, ends_on, stage_weeks,
                            created_by)
values ('5e000000-0000-4000-8000-000000000001', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'Winter', tests.today() - 1, tests.today() + 7, tests.today() + 174, 4,
        '11111111-1111-4111-8111-111111111111');
insert into public.season_members (season_id, user_id, starts_on, ready_at, added_at) values
  ('5e000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111',
   tests.today() + 7, now(), now() - interval '2 days'),
  ('5e000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222',
   tests.today() + 7, now(), now() - interval '1 day');
insert into public.goals (id, user_id, metric, measurement_kind, starts_on, ends_on, start_value,
                          visibility) values
  ('90000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222',
   'body_weight', null, tests.today() + 7, tests.today() + 174, 85, 'shared'),
  ('90000000-0000-4000-8000-000000000002', '22222222-2222-4222-8222-222222222222',
   'body_measurement', 'bauch', tests.today() + 7, tests.today() + 174, 85, 'shared');
insert into public.goal_versions (goal_id, valid_from, min_value, target_value) values
  ('90000000-0000-4000-8000-000000000001', tests.today() + 7, null, 80),
  ('90000000-0000-4000-8000-000000000002', tests.today() + 7, null, 80);
insert into public.season_goals (season_id, user_id, goal_id) values
  ('5e000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222',
   '90000000-0000-4000-8000-000000000001'),
  ('5e000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222',
   '90000000-0000-4000-8000-000000000002');

-- ---------------------------------------------------------------------------
-- The setup: set_goal_waypoints, and waypoints following the goal
-- ---------------------------------------------------------------------------
set local role authenticated;
select tests.login('22222222-2222-4222-8222-222222222222');
select lives_ok(
  format($$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "%s", "value": 83}, {"on_date": "%s", "value": 81.5}]')$$,
      tests.today() + 62, tests.today() + 90),
  'in the setup I set own targets for the ends of stages 2 and 3');
select public.set_goal_waypoints('90000000-0000-4000-8000-000000000002',
  format('[{"on_date": "%s", "value": 83}, {"on_date": "%s", "value": 81.5}]',
         tests.today() + 62, tests.today() + 90)::jsonb);
select is(
  (select count(*)::integer from public.feed_events where type like 'season%'), 0,
  'no feed event in the setup');

-- The grid changes before the start: 3-week stages end on +27, +48, +69, +90 …
reset role;
update public.seasons set stage_weeks = 3 where id = '5e000000-0000-4000-8000-000000000001';
select results_eq(
  $$select * from tests.points('90000000-0000-4000-8000-000000000001')$$,
  $$values (90, 81.50::numeric)$$,
  'a new stage length before the start: the target that is no longer on a stage end goes');
update public.seasons set stage_weeks = 4 where id = '5e000000-0000-4000-8000-000000000001';
set local role authenticated;
select tests.login('22222222-2222-4222-8222-222222222222');

-- The target changes in the setup: what lies beyond the new target goes.
select public.set_goal_waypoints('90000000-0000-4000-8000-000000000001',
  format('[{"on_date": "%s", "value": 83}, {"on_date": "%s", "value": 81.5}]',
         tests.today() + 62, tests.today() + 90)::jsonb);
select public.set_goal_waypoints('90000000-0000-4000-8000-000000000002',
  format('[{"on_date": "%s", "value": 83}, {"on_date": "%s", "value": 81.5}]',
         tests.today() + 62, tests.today() + 90)::jsonb);
select public.update_goal('90000000-0000-4000-8000-000000000001', tests.today() + 7,
  tests.today() + 174, 85, null, 82, 'shared', tests.today() + 7);
select results_eq(
  $$select * from tests.points('90000000-0000-4000-8000-000000000001')$$,
  $$values (62, 83.00::numeric)$$,
  'update_goal: a target of 82 removes the stage target 81.5 beyond it, 83 stays');
select public.update_goal('90000000-0000-4000-8000-000000000001', tests.today() + 7,
  tests.today() + 174, 83.5, null, 80, 'shared', tests.today() + 7);
select results_eq(
  $$select * from tests.points('90000000-0000-4000-8000-000000000001')$$,
  $$values (62, 83.00::numeric)$$,
  'a new start value of 83.5: 83 still lies between start and target');
select public.update_goal('90000000-0000-4000-8000-000000000001', tests.today() + 7,
  tests.today() + 174, 82.5, null, 80, 'shared', tests.today() + 7);
select is(
  (select count(*)::integer from tests.points('90000000-0000-4000-8000-000000000001')), 0,
  'a start value of 82.5: 83 lies before the start and goes');
select public.update_goal('90000000-0000-4000-8000-000000000001', tests.today() + 7,
  tests.today() + 174, 85, null, 80, 'shared', tests.today() + 7);
select public.set_goal_waypoints('90000000-0000-4000-8000-000000000001',
  format('[{"on_date": "%s", "value": 83}, {"on_date": "%s", "value": 81.5}]',
         tests.today() + 62, tests.today() + 90)::jsonb);

-- ---------------------------------------------------------------------------
-- Locked, window closed: today is the last day of stage 1
-- ---------------------------------------------------------------------------
reset role;
select tests.place(tests.today() - 27);
set local role authenticated;
select tests.login('22222222-2222-4222-8222-222222222222');
select throws_ok(
  format($$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "%s", "value": 83}]')$$, tests.today() + 28),
  '42501', 'season_goal_locked', 'locked: set_goal_waypoints is refused');
select throws_ok(
  $$select public.adjust_season_goal_waypoints('90000000-0000-4000-8000-000000000001', '[]')$$,
  '22023', 'season_window_closed', 'and outside the window the stage targets stay as they are');

-- ---------------------------------------------------------------------------
-- The window: today is the first day of stage 2 (stage ends -1, +27, +55, +83, +111, +139)
-- ---------------------------------------------------------------------------
reset role;
select tests.place(tests.today() - 28);
set local role authenticated;
select tests.login('22222222-2222-4222-8222-222222222222');
select results_eq(
  $$select * from tests.points('90000000-0000-4000-8000-000000000001')$$,
  $$values (27, 83.00::numeric), (55, 81.50)$$,
  'the setup''s stage targets: ends of stages 2 and 3');
select results_eq(
  $$select tests.line('90000000-0000-4000-8000-000000000001', -14)$$,
  $$values (84.49::numeric)$$,
  'the line two weeks ago (85 → 83 over 55 days)');

select lives_ok(
  format($$select public.adjust_season_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "%s", "value": 81.5}, {"on_date": "%s", "value": 83}]')$$,
      tests.today() + 55, tests.today() + 27),
  'the same targets again (any order) …');
select is(
  (select count(*)::integer from public.feed_events where type like 'season%') * 10
  + (select count(*)::integer from tests.points('90000000-0000-4000-8000-000000000001')), 2,
  '… change nothing: no feed event, nothing pinned');

select throws_ok(
  format($$select public.adjust_season_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "%s", "value": 84}]')$$, tests.today() - 1),
  '22023', 'waypoint_stage_over', 'the end of stage 1 is over');
select throws_ok(
  format($$select public.adjust_season_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "%s", "value": 83}]')$$, tests.today() + 20),
  '22023', 'waypoint_not_stage_end', 'a day that is not a stage''s last day is refused');
select throws_ok(
  format($$select public.adjust_season_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "%s", "value": 80}]')$$, tests.today() + 139),
  '22023', 'waypoint_not_stage_end', 'the last stage ends with the goal: its value is the target');
select throws_ok(
  format($$select public.adjust_season_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "%s", "value": 79.5}]')$$, tests.today() + 55),
  '22023', 'waypoint_outside_range', 'not beyond the target');
select throws_ok(
  format($$select public.adjust_season_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "%s", "value": 85.5}]')$$, tests.today() + 55),
  '22023', 'waypoint_outside_range', 'not before the start');
select throws_ok(
  format($$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "%s", "value": 83}]')$$, tests.today() + 27),
  '42501', 'season_goal_locked', 'in the window the plain set_goal_waypoints stays refused');

-- Own targets changed in the window (stage 5 added) – for both goals.
select lives_ok(
  format($$select public.adjust_season_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "%s", "value": 83}, {"on_date": "%s", "value": 81.5}, {"on_date": "%s", "value": 80.5}]')$$,
      tests.today() + 27, tests.today() + 55, tests.today() + 111),
  'in the window I set the targets of the current and coming stages');
select public.adjust_season_goal_waypoints('90000000-0000-4000-8000-000000000002',
  format('[{"on_date": "%s", "value": 83}, {"on_date": "%s", "value": 81.5}, {"on_date": "%s", "value": 80.5}]',
         tests.today() + 27, tests.today() + 55, tests.today() + 111)::jsonb);
select results_eq(
  $$select * from tests.points('90000000-0000-4000-8000-000000000001')$$,
  $$values (-1, 84.02::numeric), (27, 83.00), (55, 81.50), (111, 80.50)$$,
  'the line is pinned at the end of stage 1 where it stood (85 − 2 · 27/55), the rest as given');
select results_eq(
  $$select tests.line('90000000-0000-4000-8000-000000000001', -14)$$,
  $$values (84.49::numeric)$$,
  'the past is not rewritten');
select is(current_setting('app.season_adjustment', true), '',
  'the adjustment mark does not outlive the call');

-- A target change with own targets: g1 keeps, g2 re-splits (the default). The line stands at
-- 83.98 today (84.02 → 83 over 28 days); new target 81: 83 and 81.5 lie between 83.98 and
-- 81, 80.5 does not.
select results_eq(
  $$select d - tests.today()
      from unnest(public.adjust_season_goal('90000000-0000-4000-8000-000000000001', null, 81, true)) d$$,
  $$values (111)$$,
  'keep: returns the day of the target that no longer fits (stage 5)');
select results_eq(
  $$select * from tests.points('90000000-0000-4000-8000-000000000001')$$,
  $$values (-1, 84.02::numeric), (27, 83.00), (55, 81.50)$$,
  'keep: stages 2 and 3 stay, stage 5 is automatic again');
select results_eq(
  $$select tests.line('90000000-0000-4000-8000-000000000001', 83)$$,
  $$values (81.33::numeric)$$,
  'keep: at the end of stage 4 the line runs from 81.5 to the new target 81 (81.5 − 0.5 · 28/84)');
select public.adjust_season_goal('90000000-0000-4000-8000-000000000001', 82.5, 81);
select results_eq(
  $$select count(*)::integer from tests.points('90000000-0000-4000-8000-000000000001')$$,
  $$values (3)$$,
  'a new minimum alone leaves the stage targets (also with the default)');
select results_eq(
  $$select d - tests.today()
      from unnest(public.adjust_season_goal('90000000-0000-4000-8000-000000000002', null, 81)) d$$,
  $$values (27), (55), (111)$$,
  're-split (the default of the old call): all coming targets go');
select results_eq(
  $$select * from tests.points('90000000-0000-4000-8000-000000000002')$$,
  $$values (-1, 84.02::numeric)$$,
  're-split: the past (the pin at the end of stage 1) stays');
select results_eq(
  $$select tests.line('90000000-0000-4000-8000-000000000002', 83)$$,
  $$values (82.21::numeric)$$,
  're-split: straight from today''s 83.99 to 81 (83.99 − 2.99 · 83/139)');
select results_eq(
  $$select tests.line('90000000-0000-4000-8000-000000000001', -14),
           tests.line('90000000-0000-4000-8000-000000000002', -14)$$,
  $$values (84.49::numeric, 84.49::numeric)$$,
  'both: the past stays as it was');

select lives_ok(
  format($$select public.adjust_season_goal_waypoints('90000000-0000-4000-8000-000000000002',
      '[{"on_date": "%s", "value": 82}]')$$, tests.today() + 55),
  'in the same window the targets can be set again');
select results_eq(
  $$select target_id, data ->> 'stage' from public.feed_events
     where type = 'season_goal_adjusted' order by target_id$$,
  $$values ('90000000-0000-4000-8000-000000000001'::uuid, '2'::text),
           ('90000000-0000-4000-8000-000000000002'::uuid, '2'::text)$$,
  'one feed event per goal and stage across target and stage target changes');

-- ---------------------------------------------------------------------------
-- Nobody else
-- ---------------------------------------------------------------------------
select tests.login('11111111-1111-4111-8111-111111111111');
select throws_ok(
  $$select public.adjust_season_goal_waypoints('90000000-0000-4000-8000-000000000001', '[]')$$,
  '42501', 'goal_not_found', 'another participant (the admin too) cannot touch my stage targets');
select results_eq(
  $$select count(*) from public.goal_waypoints$$,
  $$values (0::bigint)$$,
  'nor read them directly');
select tests.login('55555555-5555-4555-8555-555555555555');
select throws_ok(
  $$select public.adjust_season_goal_waypoints('90000000-0000-4000-8000-000000000001', '[]')$$,
  '42501', 'goal_not_found', 'group B cannot either');
select results_eq(
  $$select (select count(*) from public.goal_line('90000000-0000-4000-8000-000000000001'))
         + (select count(*) from public.feed_events where type like 'season%')$$,
  $$values (0::bigint)$$,
  'group B gets nothing: no line, no feed event');
select tests.login('22222222-2222-4222-8222-222222222222');
select results_eq(
  $$select * from tests.points('90000000-0000-4000-8000-000000000001')$$,
  $$values (-1, 84.02::numeric), (27, 83.00), (55, 81.50)$$,
  'and my targets are as I left them');

select ok(
  not has_function_privilege('anon', 'public.adjust_season_goal_waypoints(uuid, jsonb)', 'execute')
  and not has_function_privilege('anon', 'public.adjust_season_goal(uuid, numeric, numeric, boolean)', 'execute')
  and not has_function_privilege('authenticated', 'private.season_goal_freeze_past(public.goals, date)', 'execute')
  and not has_function_privilege('authenticated', 'private.prune_goal_waypoints(uuid)', 'execute'),
  'the helpers are internal; anon calls nothing');

select * from finish();
rollback;
