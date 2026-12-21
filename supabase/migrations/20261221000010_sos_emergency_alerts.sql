-- Migration 10: SOS emergency alerts (already applied to production).
-- Switch platform_settings.sos_alerts_enabled is OFF and sos_contacts is empty by default,
-- so the Emergency buttons behave as before until contacts are added and the switch is turned ON.
-- Flow: trigger_sos() saves an emergency -> trigger sends SMS to contact 1 via the send-emergency-alert function
-- -> escalate_open_emergencies() (every 15 s) alerts the next contact after 30 s if nobody acknowledged.

create table if not exists public.sos_contacts (
  id uuid primary key default gen_random_uuid(),
  position int not null unique check (position between 1 and 3),
  name text not null,
  phone_number text not null check (phone_number ~ '^0[0-9]{9}$'),
  created_at timestamptz not null default now()
);
create table if not exists public.emergencies (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  triggered_by uuid not null references public.profiles(id) on delete cascade,
  triggered_role text not null,
  ride_id uuid references public.rides(id) on delete set null,
  lat double precision, lng double precision,
  details jsonb not null default '{}'::jsonb,
  status text not null default 'open' check (status in ('open','acknowledged','closed')),
  ack_token text not null default replace(gen_random_uuid()::text, '-', ''),
  contacts_notified int not null default 0,
  last_notified_at timestamptz,
  acknowledged_at timestamptz,
  acknowledged_by uuid references public.profiles(id) on delete set null,
  ack_method text, note text, closed_at timestamptz
);
create index if not exists idx_emergencies_status on public.emergencies (status, created_at);
alter table public.sos_contacts enable row level security;
alter table public.emergencies enable row level security;
drop policy if exists "Admins manage sos contacts" on public.sos_contacts;
create policy "Admins manage sos contacts" on public.sos_contacts for all using (public.is_admin()) with check (public.is_admin());
drop policy if exists "Admins read emergencies" on public.emergencies;
create policy "Admins read emergencies" on public.emergencies for select using (public.is_admin());
revoke all on public.sos_contacts, public.emergencies from anon, authenticated;
grant select, insert, update, delete on public.sos_contacts to authenticated;
grant select on public.emergencies to authenticated;
do $$ begin alter publication supabase_realtime add table public.emergencies; exception when others then null; end $$;

insert into public.platform_settings (key, value) values ('sos_alerts_enabled', '{"enabled": false}'::jsonb) on conflict (key) do nothing;

create or replace function public.sos_ready() returns boolean language sql stable security definer set search_path to 'public' as $function$
  select coalesce((select (value->>'enabled')::boolean from platform_settings where key = 'sos_alerts_enabled'), false)
     and exists (select 1 from sos_contacts) $function$;

create or replace function public.trigger_sos(p_ride_id uuid default null, p_lat double precision default null, p_lng double precision default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  v_uid uuid := auth.uid(); v_role text; v_name text; v_phone text; v_id uuid;
  v_pass uuid; v_drv uuid; v_plat double precision; v_plng double precision; v_paddr text; v_rstatus text;
  v_other uuid; v_on text; v_op text; v_dcode text; v_plate text; v_dlat double precision; v_dlng double precision;
  v_lat double precision; v_lng double precision;
begin
  if v_uid is null then raise exception 'Please log in first'; end if;
  if not public.sos_ready() then return jsonb_build_object('ok', true, 'alerted', false); end if;
  select role::text, full_name, phone_number into v_role, v_name, v_phone from profiles where id = v_uid;
  if v_role is null or v_role not in ('passenger', 'driver') then raise exception 'Not allowed'; end if;

  select id into v_id from emergencies where triggered_by = v_uid and status = 'open' and created_at > now() - interval '10 minutes' order by created_at desc limit 1;
  if v_id is not null then return jsonb_build_object('ok', true, 'alerted', true, 'id', v_id, 'repeat', true); end if;
  if (select count(*) from emergencies where triggered_by = v_uid and created_at > now() - interval '1 hour') >= 3 then
    raise exception 'Too many alerts. Please call 191 or 112 now.';
  end if;

  if p_ride_id is not null then
    select passenger_id, driver_id, pickup_lat, pickup_lng, pickup_address, status::text into v_pass, v_drv, v_plat, v_plng, v_paddr, v_rstatus
      from rides where id = p_ride_id and (passenger_id = v_uid or driver_id = v_uid);
    if v_pass is null then raise exception 'Ride not found'; end if;
    v_other := case when v_pass = v_uid then v_drv else v_pass end;
  elsif v_role = 'driver' then v_drv := v_uid;
  end if;
  if v_other is not null then select full_name, phone_number into v_on, v_op from profiles where id = v_other; end if;
  if v_drv is not null then select driver_code, vehicle_plate_number, current_lat, current_lng into v_dcode, v_plate, v_dlat, v_dlng from drivers where id = v_drv; end if;

  v_lat := coalesce(p_lat, case when v_role = 'driver' then v_dlat end, v_plat, v_dlat);
  v_lng := coalesce(p_lng, case when v_role = 'driver' then v_dlng end, v_plng, v_dlng);

  insert into emergencies (triggered_by, triggered_role, ride_id, lat, lng, details)
  values (v_uid, v_role, p_ride_id, v_lat, v_lng, jsonb_build_object(
    'name', v_name, 'phone', v_phone, 'other_name', v_on, 'other_phone', v_op,
    'driver_code', v_dcode, 'plate', v_plate, 'pickup_address', v_paddr, 'ride_status', v_rstatus))
  returning id into v_id;
  return jsonb_build_object('ok', true, 'alerted', true, 'id', v_id);
end $function$;

create or replace function public.notify_emergency() returns trigger language plpgsql security definer set search_path to 'public' as $function$
declare k text;
begin
  select decrypted_secret into k from vault.decrypted_secrets where name = 'sms_service_key';
  if k is null then raise warning 'sms_service_key missing from Vault; emergency SMS not sent'; return new; end if;
  perform net.http_post(url := 'https://ygdydzwhtcfuoedyxvjb.supabase.co/functions/v1/send-emergency-alert',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || k),
    body := jsonb_build_object('emergency_id', new.id, 'contact_position', 1));
  update emergencies set contacts_notified = 1, last_notified_at = now() where id = new.id;
  return new;
end $function$;
drop trigger if exists trg_notify_emergency on public.emergencies;
create trigger trg_notify_emergency after insert on public.emergencies for each row execute function public.notify_emergency();

create or replace function public.escalate_open_emergencies() returns integer language plpgsql security definer set search_path to 'public' as $function$
declare rec record; k text; n integer := 0; v_max integer;
begin
  select count(*) into v_max from sos_contacts;
  select decrypted_secret into k from vault.decrypted_secrets where name = 'sms_service_key';
  if k is null or v_max = 0 then return 0; end if;
  for rec in select id, contacts_notified from emergencies
             where status = 'open' and contacts_notified < v_max and last_notified_at < now() - interval '30 seconds' for update skip locked
  loop
    perform net.http_post(url := 'https://ygdydzwhtcfuoedyxvjb.supabase.co/functions/v1/send-emergency-alert',
      headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || k),
      body := jsonb_build_object('emergency_id', rec.id, 'contact_position', rec.contacts_notified + 1));
    update emergencies set contacts_notified = contacts_notified + 1, last_notified_at = now() where id = rec.id;
    n := n + 1;
  end loop;
  return n;
end $function$;

create or replace function public.acknowledge_emergency(p_id uuid, p_note text default null) returns boolean language plpgsql security definer set search_path to 'public' as $function$
begin
  if not public.is_admin() then raise exception 'Admins only'; end if;
  update emergencies set status = 'acknowledged', acknowledged_by = auth.uid(), acknowledged_at = now(), ack_method = 'dashboard', note = coalesce(p_note, note)
    where id = p_id and status = 'open';
  if not found then return false; end if;
  insert into admin_audit_log (admin_id, action, target_type, target_id, details) values (auth.uid(), 'acknowledge_emergency', 'emergency', p_id, jsonb_build_object('note', p_note));
  return true;
end $function$;

create or replace function public.close_emergency(p_id uuid, p_note text default null) returns boolean language plpgsql security definer set search_path to 'public' as $function$
begin
  if not public.is_admin() then raise exception 'Admins only'; end if;
  update emergencies set status = 'closed', closed_at = now(), note = coalesce(p_note, note),
    acknowledged_by = coalesce(acknowledged_by, auth.uid()), acknowledged_at = coalesce(acknowledged_at, now())
    where id = p_id and status <> 'closed';
  if not found then return false; end if;
  insert into admin_audit_log (admin_id, action, target_type, target_id, details) values (auth.uid(), 'close_emergency', 'emergency', p_id, jsonb_build_object('note', p_note));
  return true;
end $function$;

create or replace function public.acknowledge_emergency_by_token(p_token text) returns boolean language plpgsql security definer set search_path to 'public' as $function$
begin
  if p_token is null or length(p_token) < 20 then return false; end if;
  update emergencies set status = 'acknowledged', acknowledged_at = now(), ack_method = 'sms_link' where ack_token = p_token and status = 'open';
  return found;
end $function$;

revoke all on function public.sos_ready(), public.notify_emergency(), public.escalate_open_emergencies() from public, anon, authenticated;
revoke all on function public.trigger_sos(uuid, double precision, double precision), public.acknowledge_emergency(uuid, text), public.close_emergency(uuid, text), public.acknowledge_emergency_by_token(text) from public;
grant execute on function public.trigger_sos(uuid, double precision, double precision), public.acknowledge_emergency(uuid, text), public.close_emergency(uuid, text) to authenticated;
grant execute on function public.acknowledge_emergency_by_token(text) to anon, authenticated;

select cron.schedule('escalate-emergencies', '15 seconds', 'select public.escalate_open_emergencies();');
