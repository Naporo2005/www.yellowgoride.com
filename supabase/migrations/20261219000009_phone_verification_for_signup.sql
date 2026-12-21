-- Migration 9: phone number verification by SMS code (already applied to production).
-- The switch platform_settings.signup_otp_required is OFF by default.
-- OFF: new signups are verified automatically ('skipped'). ON: new signups must enter a code.

alter table public.profiles add column if not exists phone_verified_at timestamptz, add column if not exists phone_verify_method text;
update public.profiles set phone_verified_at = now(), phone_verify_method = 'existing' where phone_verified_at is null;
insert into public.platform_settings (key, value) values ('signup_otp_required', '{"enabled": false}'::jsonb) on conflict (key) do nothing;

create or replace function public.signup_otp_required() returns boolean language sql stable security definer set search_path to 'public' as $function$
  select coalesce((select (value->>'enabled')::boolean from platform_settings where key = 'signup_otp_required'), false) $function$;

create or replace function public.is_phone_verified(p_user uuid) returns boolean language sql stable security definer set search_path to 'public' as $function$
  select not public.signup_otp_required() or coalesce((select phone_verified_at is not null from profiles where id = p_user), false) $function$;

create or replace function public.guard_profiles() returns trigger language plpgsql security definer set search_path to 'public' as $function$
begin
  if auth.uid() is null or is_admin() then return new; end if;
  if current_setting('app.verifying_phone', true) = 'on' then return new; end if;
  if tg_op = 'INSERT' then
    if new.role = 'admin' then raise exception 'Not allowed'; end if;
    if new.status <> 'active' then raise exception 'Not allowed'; end if;
  else
    if new.role is distinct from old.role or new.status is distinct from old.status then raise exception 'Not allowed'; end if;
    if new.phone_number is distinct from old.phone_number then
      new.phone_verified_at := null; new.phone_verify_method := null;
    elsif new.phone_verified_at is distinct from old.phone_verified_at or new.phone_verify_method is distinct from old.phone_verify_method then
      raise exception 'Not allowed';
    end if;
  end if;
  return new;
end $function$;

create or replace function public.handle_new_user() returns trigger language plpgsql security definer set search_path to 'public' as $function$
declare
  meta jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  v_role user_role := case when meta->>'role' = 'driver' then 'driver'::user_role else 'passenger'::user_role end;
  v_name text := btrim(coalesce(meta->>'full_name', ''));
  v_phone text := normalize_phone(meta->>'phone_number');
  v_plate text := btrim(coalesce(meta->>'vehicle_plate_number', ''));
  v_email text;
  v_req boolean := public.signup_otp_required();
begin
  if length(v_name) < 2 then raise exception 'full_name is required'; end if;
  if v_phone !~ '^0[0-9]{9}$' then raise exception 'a valid phone number is required'; end if;
  if v_role = 'driver' then
    v_email := new.email;
    if v_plate = '' then raise exception 'vehicle plate number is required'; end if;
  else
    v_email := nullif(btrim(coalesce(meta->>'contact_email', '')), '');
  end if;
  insert into profiles (id, role, full_name, phone_number, email, status, phone_verified_at, phone_verify_method)
  values (new.id, v_role, v_name, v_phone, lower(v_email), 'active',
          case when v_req then null else now() end, case when v_req then null else 'skipped' end);
  if v_role = 'driver' then
    insert into drivers (id, driver_code, vehicle_plate_number, verification_status)
    values (new.id, 'YR-DRV-' || lpad(nextval('driver_code_seq')::text, 6, '0'), upper(v_plate), 'pending');
  else
    insert into passengers (id) values (new.id);
  end if;
  return new;
end $function$;

create or replace function public.verify_signup_code(p_phone text, p_code text) returns boolean language plpgsql security definer set search_path to 'public' as $function$
declare v_phone text := normalize_phone(p_phone); v_row otp_codes%rowtype;
begin
  select * into v_row from otp_codes where phone_number = v_phone and purpose = 'signup' and status = 'active' and expires_at > now() order by created_at desc limit 1 for update;
  if not found then return false; end if;
  if v_row.attempts >= 5 then update otp_codes set status = 'locked' where id = v_row.id; return false; end if;
  if v_row.otp <> btrim(coalesce(p_code, '')) then update otp_codes set attempts = attempts + 1 where id = v_row.id; return false; end if;
  update otp_codes set status = 'used', used_at = now() where id = v_row.id;
  perform set_config('app.verifying_phone', 'on', true);
  update profiles set phone_verified_at = now(), phone_verify_method = 'code' where id = v_row.user_id and phone_verified_at is null;
  perform set_config('app.verifying_phone', 'off', true);
  return true;
end $function$;

create or replace function public.enforce_phone_verified_rides() returns trigger language plpgsql security definer set search_path to 'public' as $function$
begin
  if tg_op = 'INSERT' then
    if not is_phone_verified(new.passenger_id) then raise exception 'Please verify your phone number first'; end if;
  elsif new.driver_id is not null and new.driver_id is distinct from old.driver_id then
    if not is_phone_verified(new.driver_id) then raise exception 'Please verify your phone number first'; end if;
  end if;
  return new;
end $function$;
drop trigger if exists trg_enforce_phone_verified_rides on public.rides;
create trigger trg_enforce_phone_verified_rides before insert or update on public.rides for each row execute function public.enforce_phone_verified_rides();

create or replace function public.enforce_phone_verified_drivers() returns trigger language plpgsql security definer set search_path to 'public' as $function$
begin
  if new.availability::text in ('online', 'on_trip') and (tg_op = 'INSERT' or new.availability is distinct from old.availability) then
    if not is_phone_verified(new.id) then raise exception 'Please verify your phone number first'; end if;
  end if;
  return new;
end $function$;
drop trigger if exists trg_enforce_phone_verified_drivers on public.drivers;
create trigger trg_enforce_phone_verified_drivers before insert or update on public.drivers for each row execute function public.enforce_phone_verified_drivers();

revoke all on function public.is_phone_verified(uuid), public.enforce_phone_verified_rides(), public.enforce_phone_verified_drivers() from public, anon, authenticated;
revoke all on function public.verify_signup_code(text, text), public.signup_otp_required() from public;
grant execute on function public.verify_signup_code(text, text), public.signup_otp_required() to anon, authenticated;
