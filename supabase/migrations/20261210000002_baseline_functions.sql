
-- YellowGo Ride: baseline snapshot of PRODUCTION functions (exported 2026-12-10). Part 2 of 3.
-- Secrets are NOT in this file. Functions read them from Supabase Vault at run time.
-- Vault secret names used: sms_service_key, paystack_secret_key, arkesel_api_key, arkesel_sender_id, sms_provider
set check_function_bodies = off;

CREATE OR REPLACE FUNCTION public.accept_ride(p_ride_id uuid)
 RETURNS rides
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  insert into notifications (user_id, type, title, message, body)
  values (r.passenger_id, 'ride_update', 'Driver is on the way',
          coalesce(dname, 'Your driver') || ' accepted your ride and is heading to pickup.',
          coalesce(dname, 'Your driver') || ' accepted your ride and is heading to pickup.');
  return r;
end $function$;

CREATE OR REPLACE FUNCTION public.admin_review_document(p_document_id uuid, p_decision text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_old document_status; v_new document_status; v_driver uuid;
begin
  if auth.uid() is null or not is_admin() then raise exception 'Admin only'; end if;
  if p_decision not in ('approved','rejected') then raise exception 'Decision must be approved or rejected'; end if;
  v_new := p_decision::document_status;
  select status, driver_id into v_old, v_driver from driver_documents where id = p_document_id for update;
  if not found then raise exception 'Document not found'; end if;
  update driver_documents set status = v_new, reviewed_by = auth.uid(), reviewed_at = now() where id = p_document_id;
  insert into admin_audit_log(admin_id, action, target_type, target_id, details)
  values (auth.uid(), 'review_document', 'driver_document', p_document_id, jsonb_build_object('driver_id', v_driver, 'from', v_old, 'to', v_new));
  return jsonb_build_object('document_id', p_document_id, 'from', v_old, 'to', v_new);
end $function$;

CREATE OR REPLACE FUNCTION public.admin_review_driver(p_driver_id uuid, p_decision text, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_old driver_verification_status; v_new driver_verification_status;
begin
  if auth.uid() is null or not is_admin() then raise exception 'Admin only'; end if;
  if p_decision not in ('verified','rejected','pending') then raise exception 'Decision must be verified, rejected or pending'; end if;
  v_new := p_decision::driver_verification_status;
  select verification_status into v_old from drivers where id = p_driver_id for update;
  if not found then raise exception 'Driver not found'; end if;
  update drivers set verification_status = v_new,
         availability = case when v_new <> 'verified' and availability = 'online' then 'offline'::driver_availability else availability end
   where id = p_driver_id;
  insert into admin_audit_log(admin_id, action, target_type, target_id, details)
  values (auth.uid(), 'review_driver', 'driver', p_driver_id, jsonb_build_object('from', v_old, 'to', v_new, 'note', p_note));
  return jsonb_build_object('driver_id', p_driver_id, 'from', v_old, 'to', v_new);
end $function$;

CREATE OR REPLACE FUNCTION public.admin_review_fee_payment(p_payment_id uuid, p_decision text, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_old fee_payment_status; v_new fee_payment_status;
begin
  if auth.uid() is null or not is_admin() then raise exception 'Admin only'; end if;
  if p_decision not in ('approved','rejected') then raise exception 'Decision must be approved or rejected'; end if;
  v_new := p_decision::fee_payment_status;
  select status into v_old from driver_fee_payments where id = p_payment_id for update;
  if not found then raise exception 'Payment not found'; end if;
  if v_old = 'approved' then raise exception 'Approved payments cannot be changed'; end if;
  update driver_fee_payments set status = v_new, reviewed_by = auth.uid(), reviewed_at = now(), reviewer_note = p_note where id = p_payment_id;
  insert into admin_audit_log(admin_id, action, target_type, target_id, details)
  values (auth.uid(), 'review_fee_payment', 'fee_payment', p_payment_id, jsonb_build_object('from', v_old, 'to', v_new, 'note', p_note));
  return jsonb_build_object('payment_id', p_payment_id, 'from', v_old, 'to', v_new);
end $function$;

CREATE OR REPLACE FUNCTION public.admin_review_report(p_report_id uuid, p_status text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_old report_status; v_new report_status;
begin
  if auth.uid() is null or not is_admin() then raise exception 'Admin only'; end if;
  if p_status not in ('under_review','resolved','dismissed') then raise exception 'Status must be under_review, resolved or dismissed'; end if;
  v_new := p_status::report_status;
  select status into v_old from reports where id = p_report_id for update;
  if not found then raise exception 'Report not found'; end if;
  update reports set status = v_new,
         resolved_by = case when v_new in ('resolved','dismissed') then auth.uid() else null end,
         resolved_at = case when v_new in ('resolved','dismissed') then now() else null end
   where id = p_report_id;
  insert into admin_audit_log(admin_id, action, target_type, target_id, details)
  values (auth.uid(), 'review_report', 'report', p_report_id, jsonb_build_object('from', v_old, 'to', v_new));
  return jsonb_build_object('report_id', p_report_id, 'from', v_old, 'to', v_new);
end $function$;

CREATE OR REPLACE FUNCTION public.admin_set_user_status(p_user_id uuid, p_status text, p_reason text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_old account_status; v_new account_status; v_role user_role;
begin
  if auth.uid() is null or not is_admin() then raise exception 'Admin only'; end if;
  if p_status not in ('active','suspended','banned') then raise exception 'Status must be active, suspended or banned'; end if;
  if p_user_id = auth.uid() then raise exception 'You cannot change your own status'; end if;
  v_new := p_status::account_status;
  select status, role into v_old, v_role from profiles where id = p_user_id for update;
  if not found then raise exception 'User not found'; end if;
  if v_role = 'admin' then raise exception 'Admin accounts cannot be changed here'; end if;
  update profiles set status = v_new where id = p_user_id;
  if v_new <> 'active' and v_role = 'driver' then
    update drivers set availability = 'offline' where id = p_user_id and availability = 'online';
  end if;
  insert into admin_audit_log(admin_id, action, target_type, target_id, details)
  values (auth.uid(), 'set_user_status', 'user', p_user_id, jsonb_build_object('from', v_old, 'to', v_new, 'reason', p_reason));
  return jsonb_build_object('user_id', p_user_id, 'from', v_old, 'to', v_new);
end $function$;

CREATE OR REPLACE FUNCTION public.append_notified_drivers(p_ride_id uuid, p_driver_ids uuid[])
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
AS $function$
  update rides
  set notified_driver_ids = (
    select array_agg(distinct x) from unnest(notified_driver_ids || p_driver_ids) as x
  )
  where id = p_ride_id;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_ride(p_ride_id uuid, p_reason text, p_note text DEFAULT NULL::text)
 RETURNS rides
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    insert into notifications (user_id, type, title, message, body)
    values (r.passenger_id, 'ride_update', 'Ride cancelled',
            'Your driver had to cancel this trip. Please request a new ride.',
            'Your driver had to cancel this trip. Please request a new ride.');
  end if;
  return r;
end $function$;

CREATE OR REPLACE FUNCTION public.check_signup_available(p_phone text, p_email text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'phone_taken',
      exists (select 1 from profiles where phone_number = normalize_phone(p_phone))
      or exists (select 1 from auth.users where lower(email) = normalize_phone(p_phone) || '@yellowride.local'),
    'email_taken',
      coalesce(btrim(p_email), '') <> '' and (
        exists (select 1 from profiles where lower(email) = lower(btrim(p_email)))
        or exists (select 1 from auth.users where lower(email) = lower(btrim(p_email)))
      )
  );
$function$;

CREATE OR REPLACE FUNCTION public.driver_can_see_open_ride(p_lat double precision, p_lng double precision, p_requested_at timestamp with time zone)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1 from drivers d
    where d.id = auth.uid()
      and d.availability = 'online'
      and d.verification_status = 'verified'
      and d.current_location is not null
      and d.updated_at > now() - interval '5 minutes'
      and ST_DWithin(
            d.current_location,
            ST_SetSRID(ST_MakePoint(p_lng, p_lat), 4326)::geography,
            case when now() - p_requested_at < interval '30 seconds'  then 3000
                 when now() - p_requested_at < interval '90 seconds'  then 6000
                 when now() - p_requested_at < interval '180 seconds' then 10000
                 else 15000 end)
  );
$function$;

CREATE OR REPLACE FUNCTION public.enforce_fee_clearance_before_online()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
declare cleared boolean; fee_enabled boolean;
begin
  if new.availability = 'online'
     and old.availability is distinct from 'online'
     and old.availability is distinct from 'on_trip' then
    select coalesce((value->>'enabled')::boolean, true) into fee_enabled
      from public.platform_settings where key = 'daily_fee_enabled';
    if coalesce(fee_enabled, true) then
      select is_cleared_today into cleared from driver_fee_status_today where driver_id = new.id;
      if not coalesce(cleared, false) then
        raise exception 'Driver has not paid today''s fee — cannot go online.';
      end if;
    end if;
  end if;
  return new;
end; $function$;

CREATE OR REPLACE FUNCTION public.expand_pending_ride_radius()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r record; new_radius integer; k text;
begin
  select decrypted_secret into k from vault.decrypted_secrets where name = 'sms_service_key';
  if k is null then
    raise warning 'sms_service_key missing from Vault; radius expansion skipped';
    return;
  end if;
  for r in
    select id, search_radius_km from rides
    where status = 'requested'
      and coalesce(last_expanded_at, requested_at) <= now() - interval '20 seconds'
      and search_radius_km < 20
  loop
    new_radius := r.search_radius_km + 5;
    if exists (select 1 from find_nearby_drivers(r.id, new_radius)) then
      perform net.http_post(
        url     := 'https://ygdydzwhtcfuoedyxvjb.supabase.co/functions/v1/send-ride-request-sms',
        headers := jsonb_build_object('Content-Type', 'application/json',
                                      'Authorization', 'Bearer ' || k),
        body    := jsonb_build_object('ride_id', r.id, 'radius_km', new_radius)
      );
    end if;
    update rides set search_radius_km = new_radius, last_expanded_at = now() where id = r.id;
  end loop;
end; $function$;

CREATE OR REPLACE FUNCTION public.expire_stale_rides()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare n integer;
begin
  update rides set status = 'no_driver_found'
   where status = 'requested' and driver_id is null and requested_at < now() - interval '10 minutes';
  get diagnostics n = row_count;
  return n;
end $function$;

CREATE OR REPLACE FUNCTION public.find_nearby_drivers(p_ride_id uuid, p_radius_km integer)
 RETURNS TABLE(driver_id uuid, phone_number text)
 LANGUAGE sql
 STABLE
AS $function$
  select d.id, p.phone_number
  from drivers d
  join profiles p on p.id = d.id
  join rides r on r.id = p_ride_id
  where d.availability = 'online'
    and d.verification_status = 'verified'
    and d.current_location is not null
    and r.status = 'requested'
    and r.pickup_lat is not null and r.pickup_lng is not null
    and ST_DWithin(
          d.current_location,
          ST_SetSRID(ST_MakePoint(r.pickup_lng, r.pickup_lat), 4326)::geography,
          p_radius_km * 1000
        )
    and not (d.id = any(r.notified_driver_ids))
  order by d.current_location <-> ST_SetSRID(ST_MakePoint(r.pickup_lng, r.pickup_lat), 4326)::geography;
$function$;

CREATE OR REPLACE FUNCTION public.get_payment_secret(p_name text)
 RETURNS text
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select decrypted_secret from vault.decrypted_secrets
  where name = p_name and p_name in ('paystack_secret_key');
$function$;

CREATE OR REPLACE FUNCTION public.get_sms_secret(p_name text)
 RETURNS text
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select decrypted_secret from vault.decrypted_secrets
  where name = p_name and p_name in ('arkesel_api_key','arkesel_sender_id','sms_provider');
$function$;

CREATE OR REPLACE FUNCTION public.guard_driver_documents()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.uid() is null or is_admin() then return new; end if;
  if new.status <> 'pending' or new.reviewed_by is not null or new.reviewed_at is not null then
    raise exception 'Only an admin can review documents';
  end if;
  if tg_op = 'UPDATE' and old.status <> 'pending' then
    raise exception 'Reviewed documents cannot be changed';
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.guard_drivers()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.uid() is null or is_admin() then return new; end if;
  if tg_op = 'INSERT' then raise exception 'Not allowed'; end if;
  if new.verification_status is distinct from old.verification_status then
    raise exception 'Only an admin can change verification';
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.guard_fee_payments()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.uid() is null or is_admin() then return new; end if;
  if new.status <> 'pending'
     or new.reviewed_by is not null or new.reviewed_at is not null then
    raise exception 'Only an admin can review a payment';
  end if;
  if tg_op = 'UPDATE' and old.status = 'approved' then
    raise exception 'Approved payments cannot be changed';
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.guard_profiles()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.uid() is null or is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if new.role = 'admin' then raise exception 'Not allowed'; end if;
    if new.status <> 'active' then raise exception 'Not allowed'; end if;
  else
    if new.role is distinct from old.role
       or new.status is distinct from old.status then
      raise exception 'Not allowed';
    end if;
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.handle_new_user()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  meta jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  v_role user_role := case when meta->>'role' = 'driver' then 'driver'::user_role else 'passenger'::user_role end;
  v_name text := btrim(coalesce(meta->>'full_name', ''));
  v_phone text := normalize_phone(meta->>'phone_number');
  v_plate text := btrim(coalesce(meta->>'vehicle_plate_number', ''));
  v_email text;
begin
  if length(v_name) < 2 then raise exception 'full_name is required'; end if;
  if v_phone !~ '^0[0-9]{9}$' then raise exception 'a valid phone number is required'; end if;

  if v_role = 'driver' then
    v_email := new.email;
    if v_plate = '' then raise exception 'vehicle plate number is required'; end if;
  else
    v_email := nullif(btrim(coalesce(meta->>'contact_email', '')), '');
  end if;

  insert into profiles (id, role, full_name, phone_number, email, status)
  values (new.id, v_role, v_name, v_phone, lower(v_email), 'active');

  if v_role = 'driver' then
    insert into drivers (id, driver_code, vehicle_plate_number, verification_status)
    values (new.id, 'YR-DRV-' || lpad(nextval('driver_code_seq')::text, 6, '0'), upper(v_plate), 'pending');
  else
    insert into passengers (id) values (new.id);
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.haversine_km(lat1 double precision, lng1 double precision, lat2 double precision, lng2 double precision)
 RETURNS double precision
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select 6371 * acos(
    least(1, greatest(-1,
      cos(radians(lat1)) * cos(radians(lat2)) * cos(radians(lng2) - radians(lng1)) +
      sin(radians(lat1)) * sin(radians(lat2))
    ))
  );
$function$;

CREATE OR REPLACE FUNCTION public.is_admin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1 from profiles where id = auth.uid() and role = 'admin'
  );
$function$;

CREATE OR REPLACE FUNCTION public.is_driver_online_and_verified(check_driver_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1 from drivers d
    where d.id = check_driver_id and d.availability = 'online' and d.verification_status = 'verified'
  );
$function$;

CREATE OR REPLACE FUNCTION public.normalize_phone(p text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select case
    when d ~ '^233[0-9]{9}$' then '0' || substr(d, 4)
    when d ~ '^0[0-9]{9}$'   then d
    when d ~ '^[0-9]{9}$'    then '0' || d
    else d end
  from (select regexp_replace(coalesce(p, ''), '[^0-9]', '', 'g') as d) s;
$function$;

CREATE OR REPLACE FUNCTION public.notify_new_ride_sms()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare k text;
begin
  select decrypted_secret into k from vault.decrypted_secrets where name = 'sms_service_key';
  if k is null then
    raise warning 'sms_service_key missing from Vault; SMS not sent';
    return new;
  end if;
  perform net.http_post(
    url     := 'https://ygdydzwhtcfuoedyxvjb.supabase.co/functions/v1/send-ride-request-sms',
    headers := jsonb_build_object('Content-Type', 'application/json',
                                  'Authorization', 'Bearer ' || k),
    body    := jsonb_build_object('ride_id', new.id, 'radius_km', 5)
  );
  return new;
end; $function$;

CREATE OR REPLACE FUNCTION public.rate_ride(p_ride_id uuid, p_stars integer, p_comment text DEFAULT NULL::text)
 RETURNS ratings
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare uid uuid := auth.uid(); r rides; out ratings;
begin
  if uid is null then raise exception 'Not logged in'; end if;
  if p_stars is null or p_stars < 1 or p_stars > 5 then raise exception 'Choose 1 to 5 stars'; end if;
  select * into r from rides where id = p_ride_id;
  if r.id is null or r.passenger_id <> uid then raise exception 'You can only rate your own rides'; end if;
  if r.status <> 'completed' or r.driver_id is null then raise exception 'You can rate a ride once it is completed'; end if;
  insert into ratings (ride_id, rated_by, rated_user, stars, comment)
  values (r.id, uid, r.driver_id, p_stars, nullif(left(btrim(coalesce(p_comment, '')), 500), ''))
  on conflict (ride_id, rated_by) do update set stars = excluded.stars, comment = excluded.comment
  returning * into out;
  return out;
end $function$;

CREATE OR REPLACE FUNCTION public.report_ride(p_ride_id uuid, p_reason text, p_details text DEFAULT NULL::text)
 RETURNS reports
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare uid uuid := auth.uid(); r rides; other uuid; out reports;
begin
  if uid is null then raise exception 'Not logged in'; end if;
  if coalesce(btrim(p_reason), '') = '' then raise exception 'Choose a reason'; end if;
  select * into r from rides where id = p_ride_id;
  if r.id is null or r.driver_id is null or uid not in (r.passenger_id, r.driver_id) then
    raise exception 'You can only report someone from your own ride';
  end if;
  other := case when uid = r.passenger_id then r.driver_id else r.passenger_id end;
  if exists (select 1 from reports where ride_id = r.id and reported_by = uid and status in ('open','under_review')) then
    raise exception 'You already reported this ride';
  end if;
  insert into reports (ride_id, reported_by, reported_user, reason, details, status)
  values (r.id, uid, other, left(btrim(p_reason), 200), nullif(left(btrim(coalesce(p_details, '')), 2000), ''), 'open')
  returning * into out;
  return out;
end $function$;

CREATE OR REPLACE FUNCTION public.request_ride(p_pickup_address text, p_pickup_lat double precision, p_pickup_lng double precision, p_dropoff_address text, p_dropoff_lat double precision DEFAULT NULL::double precision, p_dropoff_lng double precision DEFAULT NULL::double precision, p_distance_km numeric DEFAULT NULL::numeric)
 RETURNS rides
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare uid uuid := auth.uid(); r rides;
begin
  if uid is null then raise exception 'Not logged in'; end if;
  if not exists (select 1 from passengers where id = uid) then raise exception 'Only passengers can request rides'; end if;
  if coalesce(btrim(p_pickup_address), '') = '' or coalesce(btrim(p_dropoff_address), '') = '' then
    raise exception 'Pickup and drop-off are required';
  end if;
  update rides set status = 'no_driver_found'
   where passenger_id = uid and status = 'requested' and requested_at < now() - interval '30 minutes';
  if exists (select 1 from rides where passenger_id = uid and status in ('requested','accepted','driver_arriving','in_progress')) then
    raise exception 'You already have an active ride';
  end if;
  insert into rides (passenger_id, status, pickup_address, pickup_lat, pickup_lng, dropoff_address, dropoff_lat, dropoff_lng, distance_km)
  values (uid, 'requested', btrim(p_pickup_address), p_pickup_lat, p_pickup_lng, btrim(p_dropoff_address), p_dropoff_lat, p_dropoff_lng, p_distance_km)
  returning * into r;
  return r;
end $function$;

CREATE OR REPLACE FUNCTION public.set_availability(p_online boolean)
 RETURNS drivers
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare uid uuid := auth.uid(); d drivers;
begin
  if uid is null then raise exception 'Not logged in'; end if;
  select * into d from drivers where id = uid for update;
  if d.id is null then raise exception 'Only drivers can do this'; end if;
  if d.verification_status <> 'verified' then raise exception 'Your account has not been verified yet'; end if;
  if d.availability = 'on_trip' then raise exception 'Finish your current trip first'; end if;
  update drivers set availability = (case when p_online then 'online' else 'offline' end)::driver_availability
   where id = uid returning * into d;
  return d;
end $function$;

CREATE OR REPLACE FUNCTION public.set_updated_at()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
begin
  new.updated_at = now();
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.sync_driver_current_location()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
begin
  if new.current_lat is not null and new.current_lng is not null then
    new.current_location := ST_SetSRID(ST_MakePoint(new.current_lng, new.current_lat), 4326)::geography;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.update_driver_rating_avg()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  update public.drivers
    set rating_avg = (
      select round(avg(stars)::numeric, 2)
      from public.ratings
      where rated_user = new.rated_user
    )
  where id = new.rated_user;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.update_ride_status(p_ride_id uuid, p_status text)
 RETURNS rides
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    t := 'Trip complete'; b := 'Your trip is complete. Thanks for riding with YellowGo Ride — tap to rate your driver.';
  elsif ns = 'driver_arriving' then
    t := 'Your driver is arriving'; b := 'Your driver is nearly at the pickup point.';
  else
    t := 'Trip started'; b := 'Your trip is now in progress. Enjoy the ride!';
  end if;
  insert into notifications (user_id, type, title, message, body) values (r.passenger_id, 'ride_update', t, b, b);
  return r;
end $function$;
