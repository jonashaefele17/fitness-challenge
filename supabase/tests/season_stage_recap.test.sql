-- The stage recap (8e-2, seasons, social): season_stage_recap with concrete numbers.
-- Season "Winter" of group A from Monday 30.11.2026 to Sunday 21.02.2027 (83 days) in stages
-- of 4 weeks: stage 1 30.11.–27.12., stage 2 28.12.–24.01., stage 3 25.01.–21.02.
--   a1: weight 85 → 80 kg (the line on 27.12.: 85 − 5 · 27/83 = 83.37; weighed 20.12. and
--       26.12. 83 kg: trend 83 – reached), trainings 3 a week (weeks of stage 1: 3 · 1 · 3 · 1
--       – 2 of 4), Bauch 100 → 96 cm (the line on 27.12.: 98.70; check-in 01.12.
--       99.5 – not reached), two daily season habits (all days met · the first 14 of 28:
--       100 % and 50 %, mean 75 %).
--   a2: weight 70 → 66 kg (the line on 27.12.: 68.70; weighed 22.12. 70 – not reached), no
--       habits. b: group B.
-- Dates are fixed: the function takes the stage; the figures are as of the stage's end.

begin;
create extension if not exists pgtap with schema extensions;

select plan(10);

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
create function tests.login(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims',
    json_build_object('sub', p_user, 'role', 'authenticated')::text, true)
$$;
-- Finished trainings of a person on the first p_count days from p_monday.
create function tests.week(p_user uuid, p_monday date, p_count integer) returns void
language sql as $$
  insert into public.workouts (user_id, training_type_id, status, started_at, ended_at)
  select p_user,
         (select id from public.training_types where name = 'Studio' and owner_id is null),
         'finished',
         (p_monday + n + time '10:00') at time zone 'Europe/Berlin',
         (p_monday + n + time '11:00') at time zone 'Europe/Berlin'
    from generate_series(0, p_count - 1) n
$$;
grant execute on all functions in schema tests to authenticated;

insert into public.seasons (id, group_id, name, setup_opens_on, starts_on, ends_on, stage_weeks)
values ('5e000000-0000-4000-8000-000000000001', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'Winter', '2026-11-23', '2026-11-30', '2027-02-21', 4);
insert into public.season_members (season_id, user_id, starts_on, ready_at, added_at) values
  ('5e000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111',
   '2026-11-30', now(), '2026-11-23 10:00+01'),
  ('5e000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222',
   '2026-11-30', now(), '2026-11-23 10:01+01');

insert into public.goals (id, user_id, metric, measurement_kind, starts_on, ends_on, start_value,
                          visibility, created_at) values
  ('90000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111',
   'trainings_per_week', null, '2026-11-30', '2027-02-21', null, 'shared', '2026-11-23 10:00+01'),
  ('90000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111',
   'body_weight', null, '2026-11-30', '2027-02-21', 85, 'shared', '2026-11-23 10:01+01'),
  ('90000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111',
   'body_measurement', 'bauch', '2026-11-30', '2027-02-21', 100, 'shared', '2026-11-23 10:02+01'),
  ('90000000-0000-4000-8000-000000000004', '22222222-2222-4222-8222-222222222222',
   'body_weight', null, '2026-11-30', '2027-02-21', 70, 'shared', '2026-11-23 10:03+01');
insert into public.goal_versions (goal_id, valid_from, min_value, target_value) values
  ('90000000-0000-4000-8000-000000000001', '2026-11-30', null, 3),
  ('90000000-0000-4000-8000-000000000002', '2026-11-30', null, 80),
  ('90000000-0000-4000-8000-000000000003', '2026-11-30', null, 96),
  ('90000000-0000-4000-8000-000000000004', '2026-11-30', null, 66);
insert into public.season_goals (season_id, user_id, goal_id) values
  ('5e000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111',
   '90000000-0000-4000-8000-000000000001'),
  ('5e000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111',
   '90000000-0000-4000-8000-000000000002'),
  ('5e000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111',
   '90000000-0000-4000-8000-000000000003'),
  ('5e000000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222',
   '90000000-0000-4000-8000-000000000004');

-- Trainings of a1 in stage 1: 3 · 1 · 3 · 1; one more in stage 2 (not counted).
select tests.week('11111111-1111-4111-8111-111111111111', '2026-11-30', 3);
select tests.week('11111111-1111-4111-8111-111111111111', '2026-12-07', 1);
select tests.week('11111111-1111-4111-8111-111111111111', '2026-12-14', 3);
select tests.week('11111111-1111-4111-8111-111111111111', '2026-12-21', 1);
select tests.week('11111111-1111-4111-8111-111111111111', '2026-12-28', 3);

-- Weigh-ins (a1 weighs 81 after the stage: not counted).
insert into public.weigh_ins (user_id, measured_on, weight_kg) values
  ('11111111-1111-4111-8111-111111111111', '2026-12-01', 85),
  ('11111111-1111-4111-8111-111111111111', '2026-12-20', 83),
  ('11111111-1111-4111-8111-111111111111', '2026-12-26', 83),
  ('11111111-1111-4111-8111-111111111111', '2026-12-29', 81),
  ('22222222-2222-4222-8222-222222222222', '2026-12-22', 70);
insert into public.body_checkins (user_id, on_date, skipped) values
  ('11111111-1111-4111-8111-111111111111', '2026-12-01', false);
insert into public.body_measurements (checkin_id, kind, value)
select c.id, 'bauch', 99.5 from public.body_checkins c
 where c.user_id = '11111111-1111-4111-8111-111111111111' and c.on_date = '2026-12-01';

-- a1's season habits.
insert into public.habits (id, user_id) values
  ('ab000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111'),
  ('ab000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111');
insert into public.habit_versions (habit_id, valid_from, name, input_type, frequency, time_of_day, source) values
  ('ab000000-0000-4000-8000-000000000001', '2026-11-01', 'Schlaf', 'yes_no', 'daily', 'evening', 'manual'),
  ('ab000000-0000-4000-8000-000000000002', '2026-11-01', 'Kein Alkohol', 'yes_no', 'daily', 'evening', 'manual');
insert into public.habit_entries (habit_id, on_date, value)
select 'ab000000-0000-4000-8000-000000000001', d::date, '{"done":true}'
  from generate_series('2026-11-30'::date, '2026-12-27'::date, interval '1 day') d;
insert into public.habit_entries (habit_id, on_date, value)
select 'ab000000-0000-4000-8000-000000000002', d::date, '{"done":true}'
  from generate_series('2026-11-30'::date, '2026-12-13'::date, interval '1 day') d;
insert into public.season_habits (season_id, user_id, habit_id) values
  ('5e000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111',
   'ab000000-0000-4000-8000-000000000001'),
  ('5e000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111',
   'ab000000-0000-4000-8000-000000000002');

set local role authenticated;

-- ---------------------------------------------------------------------------
-- My own recap
-- ---------------------------------------------------------------------------
select tests.login('11111111-1111-4111-8111-111111111111');
select results_eq(
  $$select kind, metric, values_hidden, stage_target, value, reached, status
      from public.season_stage_recap('5e000000-0000-4000-8000-000000000001',
        '11111111-1111-4111-8111-111111111111', 1, 'Europe/Berlin')
     where kind = 'goal'$$,
  $$values ('goal'::text, 'trainings_per_week'::text, false, 3.00::numeric, null::numeric,
            false, 'not_reached'::text),
           ('goal', 'body_weight', false, 83.37, 83.00, true, 'not_reached'),
           ('goal', 'body_measurement', false, 98.70, 99.50, false, 'not_reached')$$,
  'my goals in the metrics'' order: weight reached its stage target, the measurement did not');
select results_eq(
  $$select weeks_counted, weeks_met
      from public.season_stage_recap('5e000000-0000-4000-8000-000000000001',
        '11111111-1111-4111-8111-111111111111', 1, 'Europe/Berlin')
     where metric = 'trainings_per_week'$$,
  $$values (4, 2)$$,
  'trainings: the weekly target in 2 of 4 weeks of the stage (not reached)');
select results_eq(
  $$select metric_label, reference_label, unit
      from public.season_stage_recap('5e000000-0000-4000-8000-000000000001',
        '11111111-1111-4111-8111-111111111111', 1, 'Europe/Berlin')
     where kind = 'goal'$$,
  $$values ('Trainings pro Woche'::text, null::text, 'per_week'::text),
           ('Körpergewicht', null, 'kg'),
           ('Körpermaß', 'Bauch', 'cm')$$,
  'with what the card needs for the goal''s name and unit');
select results_eq(
  $$select kind, habit_count, habit_quota_pct
      from public.season_stage_recap('5e000000-0000-4000-8000-000000000001',
        '11111111-1111-4111-8111-111111111111', 1, 'Europe/Berlin')
     where kind = 'habits'$$,
  $$values ('habits'::text, 2, 75.0::numeric)$$,
  'and the season habits'' mean quota within the stage (100 % and 50 %)');

select results_eq(
  $$select metric, stage_target, value, reached
      from public.season_stage_recap('5e000000-0000-4000-8000-000000000001',
        '11111111-1111-4111-8111-111111111111', 2, 'Europe/Berlin')
     where metric in ('trainings_per_week', 'body_weight')$$,
  $$values ('trainings_per_week'::text, 3.00::numeric, null::numeric, false),
           ('body_weight', 81.69, 82.00, false)$$,
  'stage 2 on its own: the trainings weeks of stage 2 only (1 of 4), weight 82 (trend of 26. and 29.12.) against the line''s 81.69');

-- ---------------------------------------------------------------------------
-- Someone else's recap: masked as goal_progress masks
-- ---------------------------------------------------------------------------
select tests.login('22222222-2222-4222-8222-222222222222');
select results_eq(
  $$select metric, values_hidden, stage_target, value, reached, status
      from public.season_stage_recap('5e000000-0000-4000-8000-000000000001',
        '11111111-1111-4111-8111-111111111111', 1, 'Europe/Berlin')
     where kind = 'goal'$$,
  $$values ('trainings_per_week'::text, false, 3.00::numeric, null::numeric, false,
            'not_reached'::text),
           ('body_weight', true, null, null, true, 'not_reached'),
           ('body_measurement', true, null, null, false, 'not_reached')$$,
  'for another member: no kg (weight not shared in kg), never cm – reached and status stay');
select results_eq(
  $$select metric, stage_target, value, reached
      from public.season_stage_recap('5e000000-0000-4000-8000-000000000001',
        '22222222-2222-4222-8222-222222222222', 1, 'Europe/Berlin')$$,
  $$values ('body_weight'::text, 68.70::numeric, 70.00::numeric, false)$$,
  'a2''s own weight goal did not reach its stage target; no habits row without season habits');

select is(
  (select count(*)::integer from public.season_stage_recap('5e000000-0000-4000-8000-000000000001',
     '11111111-1111-4111-8111-111111111111', 4, 'Europe/Berlin')), 0,
  'a stage the season does not have: nothing');

select tests.login('55555555-5555-4555-8555-555555555555');
select is(
  (select count(*)::integer from public.season_stage_recap('5e000000-0000-4000-8000-000000000001',
     '11111111-1111-4111-8111-111111111111', 1, 'Europe/Berlin')), 0,
  'group B gets nothing');

reset role;
select ok(
  not has_function_privilege('anon', 'public.season_stage_recap(uuid, uuid, integer, text)', 'execute'),
  'anon cannot call it');

select * from finish();
rollback;
