-- One SMS to the admin when a driver uploads documents (not one per file).
-- A rejected document resets it, so a re-upload alerts again.
create table if not exists public.driver_doc_alerts(
  driver_id uuid primary key references public.drivers(id) on delete cascade,
  alerted_at timestamptz not null default now());
alter table public.driver_doc_alerts enable row level security;
revoke all on public.driver_doc_alerts from anon, authenticated;

create or replace function public.alert_admin_new_driver_documents()
returns trigger language plpgsql security definer set search_path = public as $b$
declare k text; s text; who text; msg text; p record; n int;
begin
  if tg_op = 'UPDATE' and new.status = 'rejected' then
    delete from driver_doc_alerts where driver_id = new.driver_id; return new;
  end if;
  if new.status <> 'pending' or (tg_op = 'UPDATE' and new.file_url is not distinct from old.file_url) then
    return new;
  end if;
  begin  -- an SMS problem must never block an upload
    insert into driver_doc_alerts(driver_id) values (new.driver_id) on conflict do nothing;
    get diagnostics n = row_count;
    if n = 0 then return new; end if;
    select decrypted_secret into k from vault.decrypted_secrets where name = 'arkesel_api_key';
    select decrypted_secret into s from vault.decrypted_secrets where name = 'arkesel_sender_id';
    select full_name into who from profiles where id = new.driver_id;
    msg := 'YellowGo: ' || left(coalesce(who,'A driver'),40) || ' uploaded documents. Please review in the admin page.';
    for p in select regexp_replace(regexp_replace(phone_number,'\D','','g'),'^0','233') as phone
             from profiles where role = 'admin' loop
      perform net.http_post(url := 'https://sms.arkesel.com/api/v2/sms/send',
        headers := jsonb_build_object('api-key', k, 'Content-Type', 'application/json'),
        body := jsonb_build_object('sender', s, 'message', msg, 'recipients', jsonb_build_array(p.phone)));
      insert into sms_log(phone_number, message, purpose, delivery_method)
      values (p.phone, msg, 'admin_new_documents', 'arkesel');
    end loop;
  exception when others then
    raise warning 'admin document alert failed: %', sqlerrm;
  end;
  return new;
end $b$;
revoke execute on function public.alert_admin_new_driver_documents() from public, anon, authenticated;

drop trigger if exists trg_alert_admin_new_documents on public.driver_documents;
create trigger trg_alert_admin_new_documents after insert or update on public.driver_documents
for each row execute function public.alert_admin_new_driver_documents();
