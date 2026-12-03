-- Habits (personal): a habit's options are checked when a version is written.
--
-- save_habit stored the options as given. They are cast later in shared code – a
-- checklist's "remindAt" to a time in the reminder job (every 5 minutes, for everyone), a
-- choice's "score" to a number wherever a group's habits are judged – so one malformed
-- value made those fail for all. Options must be a list of objects; "remindAt" a time
-- ("08:00"), "score" a number.

create function private.habit_options_ok(p_options jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select p_options is not null
     and jsonb_typeof(p_options) = 'array'
     and not exists (
       select 1
         from jsonb_array_elements(
                case when jsonb_typeof(p_options) = 'array' then p_options else '[]'::jsonb end) o
        where jsonb_typeof(o) <> 'object'
           or (o ->> 'remindAt' is not null
               and o ->> 'remindAt' !~ '^([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?$')
           or (o ->> 'score' is not null and o ->> 'score' !~ '^[0-9]+(\.[0-9]+)?$'));
$$;
revoke all on function private.habit_options_ok(jsonb) from public, anon, authenticated;

create function private.check_habit_options()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if not private.habit_options_ok(new.options) then
    raise exception 'invalid_options' using errcode = 'P0001';
  end if;
  return new;
end;
$$;
revoke all on function private.check_habit_options() from public, anon, authenticated;

create trigger habit_versions_check_options
  before insert or update of options on public.habit_versions
  for each row execute function private.check_habit_options();
