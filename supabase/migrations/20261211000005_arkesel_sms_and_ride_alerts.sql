-- YellowGo Ride: applied to PRODUCTION on 2026-12-11.
-- All SMS now goes through Arkesel (credit-based). Vault value sms_provider = 'arkesel'.
-- Edge Functions changed (code lives in Supabase, not in this repo yet):
--   clever-responder (password-reset codes): already supported Arkesel, switched by the Vault value.
--   send-ride-request-sms (ride alerts): now Arkesel + caller check (Authorization must equal Vault sms_service_key).
--   dynamic-handler (admin broadcast SMS): now Arkesel, still admin-only.

-- Lets the system read the shared caller-check key (still executable only by service_role).
create or replace function public.get_sms_secret(p_name text)
 returns text
 language sql
 security definer
 set search_path to 'public'
as $function$
  select decrypted_secret from vault.decrypted_secrets
  where name = p_name and p_name in ('arkesel_api_key','arkesel_sender_id','sms_provider','sms_service_key');
$function$;

-- Ride-alert SMS back on.
alter table public.rides enable trigger trg_notify_new_ride_sms;
select cron.alter_job((select jobid from cron.job where jobname = 'expand-ride-radius'), active := true);
