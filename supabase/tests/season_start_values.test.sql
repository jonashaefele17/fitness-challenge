-- Season start values (seasons, social): in the start window the first day weighed sets the
-- start of my season weight goal (the 7-day trend of that day), the first Zwischenstand the
-- start of my season measurement goals; only that first day counts, a start set by hand
-- afterwards stays; a value that does not fit the target changes nothing; I am told without a
-- push; once locked nothing changes any more.
--   Group A: a1 (admin, participant without goals) · a2 (participant)
-- a2: g1 weight 85 → 80 kg (minimum 83) · g2 taille 90 → 85 cm · g3 bauch 100 → 95 cm

begin;
create extension if not exists pgtap with schema extensions;

select plan(15);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'a1@test.local'),
  ('22222222-2222-4222-8222-222222222222', 'a2@test.local');
insert into public.profiles (id, display_name, color) values
  ('11111111-1111-4111-8111-111111111111', 'A1', 'person-1'),
  ('22222222-2222-4222-8222-222222222222', 'A2', 'person-2');
insert into public.groups (id, name) values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'A');
insert into public.group_members (group_id, user_id, role) values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '11111111-1111-4111-8111-111111111111', 'admin'),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '22222222-2222-4222-8222-222222222222', 'member');

create schema tests;
grant usage on schema tests to authenticated;
create function tests.today() returns date language sql stable as $$
  select (now() at time zone 'Europe/Berlin')::date
$$;
create function tests.login(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims',
    json_build_object('sub', p_user, 'role', 'authenticated')::text, true)
$$;
create function tests.start(p_goal uuid) returns numeric
language sql stable security definer as $$
  select g.start_value from public.goals g where g.id = p_goal
$$;
-- Moves the season to start on p_start, with its participants, their goals and versions.
create function tests.place(p_start date) returns void language plpgsql as $$
begin
  update public.seasons set setup_opens_on = p_start - 3, starts_on = p_start
   where id = '5e000000-0000-4000-8000-000000000001';
  update public.season_members set starts_on = p_start
   where season_id = '5e000000-0000-4000-8000-000000000001';
  update public.goals g set starts_on = p_start
    from public.season_goals sg where sg.goal_id = g.id;
  update public.goal_versions v set valid_from = p_start
    from public.season_goals sg where sg.goal_id = v.goal_id;
end;
$$;
grant execute on function tests.today(), tests.login(uuid), tests.start(uuid) to authenticated;

set local role authenticated;
select tests.login('11111111-1111-4111-8111-111111111111');
select public.create_season('5e000000-0000-4000-8000-000000000001',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'Winter', tests.today() + 3, tests.today() + 90,
  p_participants => array['11111111-1111-4111-8111-111111111111'::uuid,
                          '22222222-2222-4222-8222-222222222222'::uuid]);

select tests.login('22222222-2222-4222-8222-222222222222');
select public.create_goal('90000000-0000-4000-8000-000000000000', 'trainings_per_week',
  tests.today(), tests.today() + 30, null, 2, 3);
select public.create_goal('90000000-0000-4000-8000-000000000001', 'body_weight',
  tests.today(), tests.today() + 30, 85, 83, 80);
select public.create_goal('90000000-0000-4000-8000-000000000002', 'body_measurement',
  tests.today(), tests.today() + 30, 90, null, 85, p_measurement_kind => 'taille');
select public.create_goal('90000000-0000-4000-8000-000000000003', 'body_measurement',
  tests.today(), tests.today() + 30, 100, null, 95, p_measurement_kind => 'bauch');
select public.link_season_goal('5e000000-0000-4000-8000-000000000001', g.id)
  from public.goals g;
select public.set_season_ready('5e000000-0000-4000-8000-000000000001', true);

-- Before the start: weighing changes nothing.
insert into public.weigh_ins (measured_on, weight_kg) values (tests.today() - 1, 84);
select is(tests.start('90000000-0000-4000-8000-000000000001'), 85.00::numeric,
  'a weigh-in before the season start leaves the start value');

-- The start day.
reset role;
select tests.place(tests.today());
set local role authenticated;
select tests.login('22222222-2222-4222-8222-222222222222');

insert into public.weigh_ins (id, measured_on, weight_kg)
values ('a0000000-0000-4000-8000-000000000001', tests.today(), 83);
select is(tests.start('90000000-0000-4000-8000-000000000001'), 83.50::numeric,
  'the first day weighed in the start window sets the start: its 7-day trend');
select results_eq(
  $$select event, data ->> 'preview', push_skipped, pushed_at is not null
      from public.notifications where target_id = '90000000-0000-4000-8000-000000000001'$$,
  $$values ('season_start_value'::text, 'Körpergewicht · 83,5 kg'::text, true, true)$$,
  'I am told in the app, without a push');
select is(
  (select min_value from public.goal_versions
    where goal_id = '90000000-0000-4000-8000-000000000001'), 83.00::numeric,
  'minimum and target stay');

-- Only the first day counts: a start set by hand afterwards stays.
select public.update_goal('90000000-0000-4000-8000-000000000001', tests.today(),
  tests.today() + 90, 84, 83, 80, 'shared', tests.today());
insert into public.weigh_ins (measured_on, weight_kg) values (tests.today() + 1, 82);
select is(tests.start('90000000-0000-4000-8000-000000000001'), 84.00::numeric,
  'a later day weighed does not overwrite a start set by hand');
update public.weigh_ins set weight_kg = 84
 where id = 'a0000000-0000-4000-8000-000000000001';
select is(tests.start('90000000-0000-4000-8000-000000000001'), 84.00::numeric,
  'correcting the first day applies it again (trend 84)');
update public.weigh_ins set weight_kg = 84.6
 where id = 'a0000000-0000-4000-8000-000000000001';
select is(tests.start('90000000-0000-4000-8000-000000000001'), 84.30::numeric,
  'and follows the corrected value');

-- The minimum (83) would lie outside start and target: nothing changes, I am told.
update public.weigh_ins set weight_kg = 81
 where id = 'a0000000-0000-4000-8000-000000000001';
select is(tests.start('90000000-0000-4000-8000-000000000001'), 84.30::numeric,
  'a measured start beyond the minimum changes nothing');
select is(
  (select count(*)::integer from public.notifications
    where target_id = '90000000-0000-4000-8000-000000000001'
      and event = 'season_start_value_conflict'), 1,
  'and says so');

-- The first Zwischenstand: taille fits, bauch (94 < target 95) would turn the goal around.
select public.save_body_checkin(tests.today(), '{"taille": 88, "bauch": 94}'::jsonb);
select is(tests.start('90000000-0000-4000-8000-000000000002'), 88.00::numeric,
  'the first Zwischenstand sets the start of a measurement goal');
select is(tests.start('90000000-0000-4000-8000-000000000003'), 100.00::numeric,
  'a value on the other side of the target changes nothing');
select results_eq(
  $$select event, data ->> 'preview' from public.notifications
     where target_id in ('90000000-0000-4000-8000-000000000002',
                         '90000000-0000-4000-8000-000000000003')
     order by event$$,
  $$values ('season_start_value'::text, 'Taille · 88,0 cm'::text),
           ('season_start_value_conflict'::text, 'Bauch · 94,0 cm'::text)$$,
  'both are told with the measured value');

-- Someone else weighing does not touch my goal.
select tests.login('11111111-1111-4111-8111-111111111111');
insert into public.weigh_ins (measured_on, weight_kg) values (tests.today(), 70);
select is(tests.start('90000000-0000-4000-8000-000000000001'), 84.30::numeric,
  'the weigh-in of another participant changes nothing of mine');

-- Day 4: locked, nothing changes any more.
reset role;
select tests.place(tests.today() - 3);
set local role authenticated;
select tests.login('22222222-2222-4222-8222-222222222222');
insert into public.weigh_ins (measured_on, weight_kg) values (tests.today() - 3, 82.5);
select is(tests.start('90000000-0000-4000-8000-000000000001'), 84.30::numeric,
  'once locked a measurement no longer sets the start');
select lives_ok(
  $$insert into public.weigh_ins (measured_on, weight_kg) values (tests.today(), 82)$$,
  'and weighing itself always works');

select * from finish();
rollback;
