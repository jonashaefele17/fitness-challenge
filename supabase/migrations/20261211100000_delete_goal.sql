-- Goals (personal): an ended goal can be deleted for good.
--
-- "Archive, never delete" keeps histories and recaps true, but it also kept every goal made
-- by mistake or only to try the editor among the ended ones forever – in particular a goal
-- created in a season's setup and taken out again before the start. discard_goal only helps
-- for 10 minutes after creating.
--
-- delete_goal removes one of my goals that is already ended early / archived (archived_at
-- set), with its versions and waypoints. Through private.can_edit_goal like every other
-- change: a goal a frame has locked (a season goal once locked – also after the season, so
-- recaps keep their goals) cannot be archived and therefore never deleted. No undo; the app
-- asks first.
create function public.delete_goal(p_goal_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not private.can_edit_goal(p_goal_id) then
    raise exception 'goal_not_found' using errcode = '42501';
  end if;
  delete from public.goals g
   where g.id = p_goal_id and g.archived_at is not null;
  if not found then
    raise exception 'goal_not_archived' using errcode = '22023';
  end if;
end;
$$;

revoke all on function public.delete_goal(uuid) from public, anon;
grant execute on function public.delete_goal(uuid) to authenticated;
