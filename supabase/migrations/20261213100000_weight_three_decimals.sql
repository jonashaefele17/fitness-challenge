-- Training module: weights and weight steps keep three decimals.
--
-- Some cable towers go in steps of 0.625 kg. With numeric(6, 2) the step was stored as 0.63
-- and a set of 1.875 kg as 1.88; the wheel then counted in steps of 0.63 (1.26, 1.89 …).
-- Device steps, device limits and set weights now hold three decimals.

alter table public.devices
  alter column weight_step type numeric(7, 3),
  alter column weight_min type numeric(7, 3),
  alter column weight_max type numeric(7, 3);

alter table public.device_types
  alter column default_weight_step type numeric(7, 3);

alter table public.workout_sets
  alter column weight_kg type numeric(7, 3);

-- Repair what the old precision rounded. 0.63 is not a real step, so it can only have been
-- 0.625. Sets logged at such a device move back onto the 0.625 grid: a value the wheel
-- counted in steps of 0.63 keeps its number of steps, anything else (typed, or rolled from a
-- typed start) goes to the nearest step.
with repaired_devices as (
  select d.id
    from public.devices d
    join public.device_types t on t.id = d.device_type_id
   where coalesce(d.weight_step, t.default_weight_step) = 0.63
)
update public.workout_sets s
   set weight_kg = case
         when mod(s.weight_kg, 0.63) = 0 then (s.weight_kg / 0.63) * 0.625
         else round(s.weight_kg / 0.625) * 0.625
       end
  from public.workout_items i
 where i.id = s.item_id
   and i.device_id in (select id from repaired_devices)
   and s.weight_kg is not null;

update public.devices set weight_step = 0.625 where weight_step = 0.63;
update public.device_types set default_weight_step = 0.625 where default_weight_step = 0.63;
