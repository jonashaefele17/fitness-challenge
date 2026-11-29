-- The goal line (8e-1, goals, personal): straight pieces between waypoints, a kink where the
-- target changes (no jump), both directions, on_track and goal_history on the same line,
-- set_goal_waypoints (owner only, levels only, inside the period, between start and
-- target), and who sees the line (masked like expected_value; another group nothing).
--   a1 has the goals · a2 is in the same group · b is in another group
-- All goals run 1.12.–31.12.2026 (30 days).

begin;
create extension if not exists pgtap with schema extensions;

select plan(36);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'a1@test.local'),
  ('22222222-2222-4222-8222-222222222222', 'a2@test.local'),
  ('33333333-3333-4333-8333-333333333333', 'b@test.local');
insert into public.profiles (id, display_name, color) values
  ('11111111-1111-4111-8111-111111111111', 'A1', 'person-1'),
  ('22222222-2222-4222-8222-222222222222', 'A2', 'person-2'),
  ('33333333-3333-4333-8333-333333333333', 'B', 'person-3');
insert into public.groups (id, name) values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'A'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'B');
insert into public.group_members (group_id, user_id, role) values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '11111111-1111-4111-8111-111111111111', 'member'),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '22222222-2222-4222-8222-222222222222', 'admin'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', '33333333-3333-4333-8333-333333333333', 'member');

create schema tests;
grant usage on schema tests to authenticated;
-- The line of a goal on a day (the private function, called as its owner would be judged).
create function tests.line(p_goal uuid, p_day date) returns numeric
language sql stable security definer as $$
  select private.goal_line_value(g, p_day) from public.goals g where g.id = p_goal
$$;
create function tests.login(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims',
    json_build_object('sub', p_user, 'role', 'authenticated')::text, true)
$$;
grant execute on all functions in schema tests to authenticated;

-- Weight of a1: 85 on 1.12., 83 on 16.12. (the 7-day trend on 16.12. is 83).
insert into public.weigh_ins (user_id, measured_on, weight_kg) values
  ('11111111-1111-4111-8111-111111111111', '2026-12-01', 85),
  ('11111111-1111-4111-8111-111111111111', '2026-12-16', 83);

set local role authenticated;
select tests.login('11111111-1111-4111-8111-111111111111');

-- g1: 85 → 80, straight · g2: one waypoint 84 on 11.12. · g3: waypoints 84 on 11.12. and
-- 81 on 21.12. · g4: target 80 → 75 from 16.12. · g5: waypoint 84 on 11.12., then target
-- 80 → 78 from 21.12. · g6: heavier, 60 → 66 with a waypoint 61 on 11.12. · g7: trainings
select public.create_goal('90000000-0000-4000-8000-000000000001', 'body_weight',
  '2026-12-01', '2026-12-31', 85, null, 80, 'shared');
select public.create_goal('90000000-0000-4000-8000-000000000002', 'body_weight',
  '2026-12-01', '2026-12-31', 85, null, 80, 'shared');
select public.create_goal('90000000-0000-4000-8000-000000000003', 'body_weight',
  '2026-12-01', '2026-12-31', 85, null, 80);
select public.create_goal('90000000-0000-4000-8000-000000000004', 'body_weight',
  '2026-12-01', '2026-12-31', 85, null, 80);
select public.create_goal('90000000-0000-4000-8000-000000000005', 'body_weight',
  '2026-12-01', '2026-12-31', 85, null, 80, 'shared');
select public.create_goal('90000000-0000-4000-8000-000000000006', 'body_weight',
  '2026-12-01', '2026-12-31', 60, null, 66);
select public.create_goal('90000000-0000-4000-8000-000000000007', 'trainings_per_week',
  '2026-11-30', '2026-12-27', null, null, 3);

-- ---------------------------------------------------------------------------
-- The line
-- ---------------------------------------------------------------------------
select results_eq(
  $$select tests.line('90000000-0000-4000-8000-000000000001', d::date)
      from unnest(array['2026-11-20', '2026-12-01', '2026-12-16', '2026-12-31', '2027-01-10']) d$$,
  $$values (85.00::numeric), (85.00), (82.50), (80.00), (80.00)$$,
  'plain goal: start before the start, 82.5 halfway, the target at and after the end');

select lives_ok(
  $$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000002',
      '[{"on_date": "2026-12-11", "value": 84}]')$$,
  'the owner sets a waypoint');
select results_eq(
  $$select tests.line('90000000-0000-4000-8000-000000000002', d::date)
      from unnest(array['2026-12-06', '2026-12-11', '2026-12-21', '2026-12-31']) d$$,
  $$values (84.50::numeric), (84.00), (82.00), (80.00)$$,
  'one waypoint: 85 → 84 over 10 days, then 84 → 80 over 20 days');

select public.set_goal_waypoints('90000000-0000-4000-8000-000000000003',
  '[{"on_date": "2026-12-21", "value": 81}, {"on_date": "2026-12-11", "value": 84}]');
select results_eq(
  $$select tests.line('90000000-0000-4000-8000-000000000003', d::date)
      from unnest(array['2026-12-06', '2026-12-16', '2026-12-26']) d$$,
  $$values (84.50::numeric), (82.50), (80.50)$$,
  'two waypoints (given in any order): three straight pieces');

-- A target change without waypoints: from 16.12. the target is 75.
select public.update_goal('90000000-0000-4000-8000-000000000004', '2026-12-01', '2026-12-31',
  85, null, 75, 'private', '2026-12-16');
select results_eq(
  $$select tests.line('90000000-0000-4000-8000-000000000004', d::date)
      from unnest(array['2026-12-15', '2026-12-16', '2026-12-26', '2026-12-31']) d$$,
  $$values (82.67::numeric), (82.50), (77.50), (75.00)$$,
  'target change: the old line up to the change, no jump on its day (82.5, not 80), then on to the new target');
select results_eq(
  $$select expected_value, target_value from public.goal_progress(null, '2026-12-16')
     where id = '90000000-0000-4000-8000-000000000004'$$,
  $$values (82.50::numeric, 75.00::numeric)$$,
  'goal_progress: the line on the day of the change is the old line''s value');

-- A target change after a waypoint: 84 on 11.12., from 21.12. target 78.
select public.set_goal_waypoints('90000000-0000-4000-8000-000000000005',
  '[{"on_date": "2026-12-11", "value": 84}]');
select public.update_goal('90000000-0000-4000-8000-000000000005', '2026-12-01', '2026-12-31',
  85, null, 78, 'shared', '2026-12-21');
select results_eq(
  $$select tests.line('90000000-0000-4000-8000-000000000005', d::date)
      from unnest(array['2026-12-11', '2026-12-16', '2026-12-21', '2026-12-26', '2026-12-31']) d$$,
  $$values (84.00::numeric), (83.00), (82.00), (80.00), (78.00)$$,
  'waypoint then target change: through the waypoint, kink at 82 on 21.12., on to 78');
select results_eq(
  $$select on_date, value, waypoint from public.goal_line('90000000-0000-4000-8000-000000000005')$$,
  $$values ('2026-12-01'::date, 85.00::numeric, false), ('2026-12-11', 84.00, true),
           ('2026-12-21', 82.00, false), ('2026-12-31', 78.00, false)$$,
  'goal_line: the knots – start, the waypoint, the kink, the end');

-- Heavier is better.
select public.set_goal_waypoints('90000000-0000-4000-8000-000000000006',
  '[{"on_date": "2026-12-11", "value": 61}]');
select results_eq(
  $$select tests.line('90000000-0000-4000-8000-000000000006', d::date)
      from unnest(array['2026-12-06', '2026-12-21', '2026-12-31']) d$$,
  $$values (60.50::numeric), (63.50), (66.00)$$,
  'a goal that gets heavier: the same pieces upwards');
select throws_ok(
  $$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000006',
      '[{"on_date": "2026-12-11", "value": 59.5}]')$$,
  '22023', 'waypoint_outside_range', 'heavier: a waypoint below the start is refused');
select throws_ok(
  $$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000006',
      '[{"on_date": "2026-12-11", "value": 66.5}]')$$,
  '22023', 'waypoint_outside_range', 'heavier: a waypoint beyond the target is refused');
select lives_ok(
  $$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000006',
      '[{"on_date": "2026-12-11", "value": 60}, {"on_date": "2026-12-21", "value": 66}]')$$,
  'start and target themselves are allowed (inclusive)');

-- ---------------------------------------------------------------------------
-- on_track and goal_history on the same line (as of 16.12.: trend 83)
-- ---------------------------------------------------------------------------
select results_eq(
  $$select id, current_value, expected_value, on_track from public.goal_progress(null, '2026-12-16')
     where id in ('90000000-0000-4000-8000-000000000001', '90000000-0000-4000-8000-000000000002')
     order by id$$,
  $$values ('90000000-0000-4000-8000-000000000001'::uuid, 83.00::numeric, 82.50::numeric, false),
           ('90000000-0000-4000-8000-000000000002'::uuid, 83.00, 83.00, true)$$,
  'on_track against the line: behind the straight line, on the line with the slower start');
select results_eq(
  $$select on_date, value, expected_value
      from public.goal_history('90000000-0000-4000-8000-000000000002', '2026-12-16')$$,
  $$values ('2026-12-01'::date, 85.00::numeric, 85.00::numeric), ('2026-12-16', 83.00, 83.00)$$,
  'goal_history: the same line per point');
select results_eq(
  $$select on_date, expected_value, target_value
      from public.goal_history('90000000-0000-4000-8000-000000000004', '2026-12-16')$$,
  $$values ('2026-12-01'::date, 85.00::numeric, 80.00::numeric), ('2026-12-16', 82.50, 75.00)$$,
  'goal_history after a target change: no jump on its day, the new target valid from then');

-- ---------------------------------------------------------------------------
-- set_goal_waypoints: checks
-- ---------------------------------------------------------------------------
select throws_ok(
  $$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000007',
      '[{"on_date": "2026-12-11", "value": 3}]')$$,
  '22023', 'waypoints_only_for_levels', 'a rate goal has no line');
select throws_ok(
  $$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "2026-12-01", "value": 84}]')$$,
  '22023', 'waypoint_outside_period', 'not on the start day');
select throws_ok(
  $$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "2026-12-31", "value": 84}]')$$,
  '22023', 'waypoint_outside_period', 'not on the end day');
select throws_ok(
  $$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "2027-01-05", "value": 84}]')$$,
  '22023', 'waypoint_outside_period', 'not after the end');
select throws_ok(
  $$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "2026-12-11", "value": 85.5}]')$$,
  '22023', 'waypoint_outside_range', 'lighter: not above the start');
select throws_ok(
  $$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "2026-12-11", "value": 79.5}]')$$,
  '22023', 'waypoint_outside_range', 'lighter: not beyond the target');
select throws_ok(
  $$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "2026-12-11", "value": 84}, {"on_date": "2026-12-11", "value": 83}]')$$,
  '22023', 'duplicate_waypoint', 'a day only once');
select throws_ok(
  $$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000001',
      '[{"on_date": "elf", "value": 84}]')$$,
  '22023', 'invalid_waypoints', 'a day must be a date');
select throws_ok(
  $$insert into public.goal_waypoints (goal_id, on_date, value)
    values ('90000000-0000-4000-8000-000000000001', '2026-12-11', 84)$$,
  '42501', null, 'waypoints are not written directly');
select results_eq(
  $$select tests.line('90000000-0000-4000-8000-000000000001', '2026-12-16')$$,
  $$values (82.50::numeric)$$,
  'a refused call changes nothing');

-- Back to the straight line.
select public.set_goal_waypoints('90000000-0000-4000-8000-000000000003', '[]');
select results_eq(
  $$select (select count(*) from public.goal_waypoints
             where goal_id = '90000000-0000-4000-8000-000000000003'),
           tests.line('90000000-0000-4000-8000-000000000003', '2026-12-16')$$,
  $$values (0::bigint, 82.50::numeric)$$,
  'an empty list removes the waypoints: the straight line again');
select results_eq(
  $$select count(*) from public.goal_line('90000000-0000-4000-8000-000000000007')$$,
  $$values (0::bigint)$$,
  'goal_line: nothing for a rate goal');

-- ---------------------------------------------------------------------------
-- Who sees what
-- ---------------------------------------------------------------------------
select tests.login('22222222-2222-4222-8222-222222222222');
select results_eq(
  $$select count(*) from public.goal_waypoints$$,
  $$values (0::bigint)$$,
  'the waypoints are the owner''s only (RLS)');
select throws_ok(
  $$select public.set_goal_waypoints('90000000-0000-4000-8000-000000000002', '[]')$$,
  '42501', 'goal_not_found', 'someone else cannot set my waypoints');
select results_eq(
  $$select tests.line('90000000-0000-4000-8000-000000000002', '2026-12-21')$$,
  $$values (82.00::numeric)$$,
  'and they stay');
select results_eq(
  $$select on_date, value, waypoint from public.goal_line('90000000-0000-4000-8000-000000000002')$$,
  $$values ('2026-12-01'::date, null::numeric, false), ('2026-12-11', null, true),
           ('2026-12-31', null, false)$$,
  'a shared weight goal, weight not shared in kg: the line''s days without kg');
select results_eq(
  $$select count(*) from public.goal_line('90000000-0000-4000-8000-000000000003')$$,
  $$values (0::bigint)$$,
  'nothing of a private goal');

select tests.login('11111111-1111-4111-8111-111111111111');
insert into public.body_settings (weight_share) values ('kg');
select tests.login('22222222-2222-4222-8222-222222222222');
select results_eq(
  $$select value from public.goal_line('90000000-0000-4000-8000-000000000002')$$,
  $$values (85.00::numeric), (84.00), (80.00)$$,
  'weight shared in kg: the line with its values');
select results_eq(
  $$select expected_value from public.goal_progress('11111111-1111-4111-8111-111111111111', '2026-12-21')
     where id = '90000000-0000-4000-8000-000000000002'$$,
  $$values (82.00::numeric)$$,
  'and goal_progress shows the same line to the group');

select tests.login('33333333-3333-4333-8333-333333333333');
select results_eq(
  $$select (select count(*) from public.goal_line('90000000-0000-4000-8000-000000000002')),
           (select count(*) from public.goal_line('90000000-0000-4000-8000-000000000005'))$$,
  $$values (0::bigint, 0::bigint)$$,
  'another group sees nothing of the line');

select tests.login('11111111-1111-4111-8111-111111111111');
select results_eq(
  $$select count(*) from public.goal_waypoints$$,
  $$values (4::bigint)$$,
  'the owner reads their waypoints (g2, g5, two of g6)');

select * from finish();
rollback;
