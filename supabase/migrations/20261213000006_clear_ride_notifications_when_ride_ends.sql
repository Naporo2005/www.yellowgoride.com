-- YellowGo Ride: 2026-12-13.
-- Ride notifications ("driver accepted", "driver arriving", "trip started") are now tied to their ride
-- and are deleted automatically when the ride is completed, cancelled, or finds no driver.
-- Other notification types (promo, account, verification, fee payment) are not touched.

alter table public.notifications add column if not exists ride_id uuid references public.rides(id) on delete cascade;
create index if not exists idx_notifications_ride on public.notifications (ride_id);

-- When a ride ends, remove every notification that belongs to it.
create or replace function public.cleanup_ride_notifications()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if new.status in ('completed', 'cancelled', 'no_driver_found') and old.status is distinct from new.status then
    delete from public.notifications where ride_id = new.id;
  end if;
  return new;
end $function$;

drop trigger if exists trg_cleanup_ride_notifications on public.rides;
create trigger trg_cleanup_ride_notifications
  after update of status on public.rides
  for each row execute function public.cleanup_ride_notifications();

-- accept_ride: same as before, but the notification is linked to the ride.
create or replace function public.accept_ride(p_ride_id uuid)
 returns rides
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare uid uuid := auth.uid(); r rides; o rides; dname text;
begin
  if uid is null then raise exception 'Not logged in'; end if;
  select * into r from rides where id = p_ride_id and driver_id = uid and status in ('accepted','driver_arriving','in_progress');
  if r.id is not null then return r; end if;
  if not is_driver_online_and_verified(uid) then raise exception 'You must be verified and online to accept rides'; end if;
  if exists (select 1 from rides where driver_id = uid and status in ('accepted','driver_arriving','in_progress')) then
    raise exception 'You already have an active trip';
  end if;
  select * into o from rides where id = p_ride_id and status = 'requested' and driver_id is null for update;
  if o.id is null then
    select * into r from rides where id = p_ride_id and driver_id = uid and status in ('accepted','driver_arriving','in_progress');
    if r.id is not null then return r; end if;
    raise exception 'This ride was already taken by another driver';
  end if;
  if not driver_can_see_open_ride(o.pickup_lat, o.pickup_lng, o.requested_at) then
    raise exception 'This ride is too far from your location';
  end if;
  update rides set driver_id = uid, accepted_by = uid, status = 'accepted', accepted_at = now()
   where id = o.id returning * into r;
  update drivers set availability = 'on_trip' where id = uid;
  select full_name into dname from profiles where id = uid;
  insert into notifications (user_id, ride_id, type, title, message, body)
  values (r.passenger_id, r.id, 'ride_update', 'Driver is on the way',
          coalesce(dname, 'Your driver') || ' accepted your ride and is heading to pickup.',
          coalesce(dname, 'Your driver') || ' accepted your ride and is heading to pickup.');
  return r;
end $function$;

-- update_ride_status: progress notifications are linked to the ride; no "trip complete" notification
-- is created any more (the passenger page already opens the rating page when a trip completes).
create or replace function public.update_ride_status(p_ride_id uuid, p_status text)
 returns rides
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare uid uuid := auth.uid(); r rides; ns ride_status; t text; b text;
begin
  if uid is null then raise exception 'Not logged in'; end if;
  begin ns := p_status::ride_status; exception when others then raise exception 'Unknown status'; end;
  select * into r from rides where id = p_ride_id for update;
  if r.id is null or r.driver_id is distinct from uid then raise exception 'This is not your ride'; end if;
  if not ((r.status = 'accepted' and ns = 'driver_arriving')
       or (r.status = 'driver_arriving' and ns = 'in_progress')
       or (r.status = 'in_progress' and ns = 'completed')) then
    raise exception 'That status change is not allowed';
  end if;
  update rides set status = ns,
         started_at   = case when ns = 'in_progress' then now() else started_at end,
         completed_at = case when ns = 'completed'   then now() else completed_at end
   where id = r.id returning * into r;
  if ns = 'completed' then
    update drivers set availability = 'online', total_trips = coalesce(total_trips, 0) + 1 where id = uid;
  else
    if ns = 'driver_arriving' then
      t := 'Your driver is arriving'; b := 'Your driver is nearly at the pickup point.';
    else
      t := 'Trip started'; b := 'Your trip is now in progress. Enjoy the ride!';
    end if;
    insert into notifications (user_id, ride_id, type, title, message, body) values (r.passenger_id, r.id, 'ride_update', t, b, b);
  end if;
  return r;
end $function$;

-- cancel_ride: same as before without the extra "ride cancelled" notification
-- (the passenger page shows the cancellation on screen).
create or replace function public.cancel_ride(p_ride_id uuid, p_reason text, p_note text default null::text)
 returns rides
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare uid uuid := auth.uid(); r rides; reason cancel_reason_type;
begin
  if uid is null then raise exception 'Not logged in'; end if;
  begin reason := p_reason::cancel_reason_type; exception when others then raise exception 'Unknown cancel reason'; end;
  select * into r from rides where id = p_ride_id for update;
  if r.id is null then raise exception 'Ride not found'; end if;
  if uid = r.passenger_id then
    if r.status <> 'requested' then raise exception 'You can only cancel before a driver accepts'; end if;
  elsif uid = r.driver_id then
    if r.status not in ('accepted','driver_arriving','in_progress') then raise exception 'This ride cannot be cancelled'; end if;
  else
    raise exception 'This is not your ride';
  end if;
  update rides set status = 'cancelled', cancel_reason = reason, cancel_reason_note = p_note,
         cancelled_by = uid, cancelled_at = now()
   where id = r.id returning * into r;
  if uid = r.driver_id then
    update drivers set availability = 'online' where id = uid;
  end if;
  return r;
end $function$;
