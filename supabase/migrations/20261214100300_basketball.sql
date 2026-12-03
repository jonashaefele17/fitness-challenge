-- Training types: Basketball as a default type for everyone (one entry with a duration, like
-- Fußball), with its own icon. Listed after Fußball (40), before Tischtennis (45).

insert into public.training_types (name, kind, with_distance, sort, icon)
values ('Basketball', 'duration', false, 42, 'basketball');
