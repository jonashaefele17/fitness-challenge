-- Stages of a season (8e-1, seasons, social): the length (default 4 weeks, 2 to 8), set when
-- creating and changeable until the start like the other frame fields; the stages computed
-- (a shorter last one, the current one marked; group_seasons carries stage x of y); who sees
-- them (group B nothing, the super admin yes); and a locked season goal's waypoints refused
-- through the goals module's can_edit_goal.
--   Group A: a1 (admin, participant) · a2 (member) · Group B: b · sa: super admin
-- Dates are relative to today in Berlin, so the test does not depend on the day it runs.

begin;
create extension if not exists pgtap with schema extensions;

select plan(19);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'a1@test.local'),
  ('22222222-2222-4222-8222-222222222222', 'a2@test.local'),
  ('55555555-5555-4555-8555-555555555555', 'b@test.local'),
  ('77777777-7777-4777-8777-777777777777', 'sa@test.local');
insert into public.profiles (id, display_name, color, is_super_admin) values
  ('11111111-1111-4111-8111-111111111111', 'A1', 'person-1', false),
  ('22222222-2222-4222-8222-222222222222', 'A2', 'person-2', false),
  ('55555555-5555-4555-8555-555555555555', 'B', 'person-5', false),
  ('77777777-7777-4777-8777-777777777777', 'SA', 'person-7', true);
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
grant execute on all functions in schema tests to authenticated;

set local role authenticated;
select tests.login('11111111-1111-4111-8111-111111111111');

-- ---------------------------------------------------------------------------
-- Length when creating
-- ---------------------------------------------------------------------------
select throws_ok(
  $$select public.create_season(null, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'X',
      tests.today() + 3, tests.today() + 72, p_stage_weeks => 1)$$,
  '22023', 'invalid_stage_weeks', 'stages of 1 week are refused');
select throws_ok(
  $$select public.create_season(null, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'X',
      tests.today() + 3, tests.today() + 72, p_stage_weeks => 9)$$,
  '22023', 'invalid_stage_weeks', 'stages of 9 weeks are refused');

-- S1: 10 weeks (70 days) from today + 3, stages of 4 weeks by default.
select public.create_season('5e000000-0000-4000-8000-000000000001',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'Winter', tests.today() + 3, tests.today() + 72,
  p_participants => array['11111111-1111-4111-8111-111111111111'::uuid]);
-- S2: later, with the longest stages.
select public.create_season('5e000000-0000-4000-8000-000000000002',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'Sommer', tests.today() + 100, tests.today() + 199,
  p_participants => array['11111111-1111-4111-8111-111111111111'::uuid], p_stage_weeks => 8);
select results_eq(
  $$select name, stage_weeks::integer from public.seasons order by starts_on$$,
  $$values ('Winter'::text, 4), ('Sommer', 8)$$,
  'default 4 weeks; 8 is allowed');

select results_eq(
  $$select stage_number, starts_on - tests.today(), ends_on - tests.today(), is_current
      from public.season_stages('5e000000-0000-4000-8000-000000000001', tests.today())$$,
  $$values (1, 3, 30, false), (2, 31, 58, false), (3, 59, 72, false)$$,
  '10 weeks in stages of 4: 4 + 4 + a shorter last one of 2 weeks; none current before the start');
select results_eq(
  $$select stage_weeks, stage_number, stage_count, stage_ends_on
      from public.group_seasons('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', tests.today())
     where id = '5e000000-0000-4000-8000-000000000001'$$,
  $$values (4, null::integer, 3, null::date)$$,
  'group_seasons: the length and the count; no current stage before the start');

-- ---------------------------------------------------------------------------
-- Changing until the start
-- ---------------------------------------------------------------------------
select public.update_season('5e000000-0000-4000-8000-000000000001', 'Winter', tests.today() + 3,
  tests.today() + 72, tests.today(), false, null, '{trainings_per_week}', 2);
select results_eq(
  $$select count(*)::integer, max(ends_on) - tests.today()
      from public.season_stages('5e000000-0000-4000-8000-000000000001', tests.today())$$,
  $$values (5, 72)$$,
  'before the start the admin changes the length: 2 weeks give 5 stages');
select throws_ok(
  $$select public.update_season('5e000000-0000-4000-8000-000000000001', 'Winter', tests.today() + 3,
      tests.today() + 72, tests.today(), false, null, '{trainings_per_week}', 10)$$,
  '22023', 'invalid_stage_weeks', 'and the bounds hold when changing');
select public.update_season('5e000000-0000-4000-8000-000000000001', 'Winter', tests.today() + 3,
  tests.today() + 72, tests.today(), false, null, '{trainings_per_week}');
select results_eq(
  $$select stage_weeks::integer from public.seasons where id = '5e000000-0000-4000-8000-000000000001'$$,
  $$values (2)$$,
  'a call without the length (old callers) keeps it');
select public.update_season('5e000000-0000-4000-8000-000000000001', 'Winter', tests.today() + 3,
  tests.today() + 72, tests.today(), false, null, '{trainings_per_week}', 4);

-- a1's season goals: trainings (required) and weight, a waypoint while not locked, ready.
select public.create_goal('90000000-0000-4000-8000-000000000001', 'trainings_per_week',
  tests.today() + 3, tests.today() + 72, null, null, 3, 'shared');
select public.create_goal('90000000-0000-4000-8000-000000000002', 'body_weight',
  tests.today() + 3, tests.today() + 72, 85, null, 80, 'shared');
select public.link_season_goal('5e000000-0000-4000-8000-000000000001', '90000000-0000-4000-8000-000000000001');
select public.link_season_goal('5e000000-0000-4000-8000-000000000001', '90000000-0000-4000-8000-000000000002');
select lives_ok(
  format($$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000002',
      '[{"on_date": "%s", "value": 83}]')$$, tests.today() + 30),
  'before the lock the owner sets a waypoint on a season goal');
select public.set_season_ready('5e000000-0000-4000-8000-000000000001', true);

-- ---------------------------------------------------------------------------
-- Running: the season started 30 days ago (moved as the database owner)
-- ---------------------------------------------------------------------------
reset role;
update public.seasons
   set setup_opens_on = tests.today() - 35, starts_on = tests.today() - 30,
       ends_on = tests.today() + 39
 where id = '5e000000-0000-4000-8000-000000000001';
set local role authenticated;
select tests.login('11111111-1111-4111-8111-111111111111');

select results_eq(
  $$select stage_number, starts_on - tests.today(), ends_on - tests.today(), is_current
      from public.season_stages('5e000000-0000-4000-8000-000000000001', tests.today())$$,
  $$values (1, -30, -3, false), (2, -2, 25, true), (3, 26, 39, false)$$,
  'day 31 of the season lies in stage 2');
select results_eq(
  $$select stage_number, stage_count, stage_ends_on - tests.today(), week_number
      from public.group_seasons('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', tests.today())
     where id = '5e000000-0000-4000-8000-000000000001'$$,
  $$values (2, 3, 25, 5)$$,
  'group_seasons: stage 2 of 3, until its last day (week 5)');
select results_eq(
  $$select stage_number from public.season_stages('5e000000-0000-4000-8000-000000000001',
      tests.today() + 39) where is_current$$,
  $$values (3)$$,
  'the last day belongs to the last stage');
select results_eq(
  $$select count(*) from public.season_stages('5e000000-0000-4000-8000-000000000001',
      tests.today() + 40) where is_current$$,
  $$values (0::bigint)$$,
  'after the end no stage is current');

select throws_ok(
  $$select public.update_season('5e000000-0000-4000-8000-000000000001', 'Winter',
      tests.today() - 30, tests.today() + 39, tests.today() - 35, false, null,
      '{trainings_per_week}', 2)$$,
  '22023', 'season_started', 'after the start the length is fixed');
select lives_ok(
  $$select public.update_season('5e000000-0000-4000-8000-000000000001', 'Winterform',
      tests.today() - 30, tests.today() + 39, tests.today() - 35, false, null,
      '{trainings_per_week}')$$,
  'the name still changes (the length left out)');

select throws_ok(
  format($$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000002',
      '[{"on_date": "%s", "value": 82}]')$$, tests.today() + 30),
  '42501', 'season_goal_locked', 'a locked season goal: its waypoints are refused');

-- ---------------------------------------------------------------------------
-- Who sees the stages
-- ---------------------------------------------------------------------------
select tests.login('22222222-2222-4222-8222-222222222222');
select results_eq(
  $$select count(*) from public.season_stages('5e000000-0000-4000-8000-000000000001', tests.today())$$,
  $$values (3::bigint)$$,
  'a member of the group (not participating) sees the stages');
select tests.login('55555555-5555-4555-8555-555555555555');
select results_eq(
  $$select count(*) from public.season_stages('5e000000-0000-4000-8000-000000000001', tests.today())$$,
  $$values (0::bigint)$$,
  'group B sees nothing');
select tests.login('77777777-7777-4777-8777-777777777777');
select results_eq(
  $$select count(*) from public.season_stages('5e000000-0000-4000-8000-000000000001', tests.today())$$,
  $$values (3::bigint)$$,
  'the super admin sees them');

select * from finish();
rollback;
