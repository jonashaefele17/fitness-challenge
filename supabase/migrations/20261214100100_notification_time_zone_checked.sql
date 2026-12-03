-- Notifications: notification_prefs.time_zone is always a zone the database knows.
--
-- The app stores what the browser reports, unchecked. The shared jobs evaluate it with
-- "at time zone" for every person (quiet hours in claim_push_deliveries, the reminder and
-- feed jobs, the day of a feed card), so one unknown value – some browsers report
-- "Etc/Unknown" – made those statements fail for everyone. An unknown zone now falls back to
-- the default instead of being stored.

create function private.known_time_zone(p_time_zone text)
returns text
language sql
stable
set search_path = ''
as $$
  select coalesce(
    (select n.name from pg_catalog.pg_timezone_names n where n.name = p_time_zone),
    'Europe/Berlin');
$$;
revoke all on function private.known_time_zone(text) from public, anon, authenticated;

create function private.notification_prefs_known_time_zone()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.time_zone := private.known_time_zone(new.time_zone);
  return new;
end;
$$;
revoke all on function private.notification_prefs_known_time_zone() from public, anon, authenticated;

create trigger notification_prefs_known_time_zone
  before insert or update of time_zone on public.notification_prefs
  for each row execute function private.notification_prefs_known_time_zone();

update public.notification_prefs
   set time_zone = private.known_time_zone(time_zone)
 where time_zone <> private.known_time_zone(time_zone);
