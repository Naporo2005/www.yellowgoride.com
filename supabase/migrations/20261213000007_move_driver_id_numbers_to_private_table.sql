-- YellowGo Ride: applied to PRODUCTION on 2026-12-13.
-- Driver national ID and licence numbers moved out of the drivers table into driver_private,
-- so a passenger on a ride (who may read the matched driver's row) can no longer see them.
-- Readable/writable only by the driver themself; admins can read.

create table public.driver_private (
  driver_id uuid primary key references public.drivers(id) on delete cascade,
  national_id_number text unique,
  license_number text,
  updated_at timestamptz not null default now()
);
alter table public.driver_private enable row level security;
revoke all on public.driver_private from anon, authenticated;
grant select, insert, update on public.driver_private to authenticated;
create policy "Drivers read own private details" on public.driver_private for select using (driver_id = auth.uid());
create policy "Drivers add own private details" on public.driver_private for insert with check (driver_id = auth.uid());
create policy "Drivers update own private details" on public.driver_private for update using (driver_id = auth.uid()) with check (driver_id = auth.uid());
create policy "Admins read private details" on public.driver_private for select using (is_admin());
create trigger trg_driver_private_updated before update on public.driver_private for each row execute function set_updated_at();

-- copy existing values (none existed at the time), then drop the old columns
insert into public.driver_private (driver_id, national_id_number, license_number)
select id, national_id_number, license_number from public.drivers
where national_id_number is not null or license_number is not null;

alter table public.drivers drop column if exists national_id_number;
alter table public.drivers drop column if exists license_number;
