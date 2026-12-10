# YellowGo Ride: database files

These files are a dated snapshot of the PRODUCTION database
(project ref ygdydzwhtcfuoedyxvjb), exported on 2026-12-10.

Run them in order:
1. migrations/20261210000001_baseline_schema.sql (extensions, types, tables, constraints, indexes, RLS on)
2. migrations/20261210000002_baseline_functions.sql (all application functions)
3. migrations/20261210000003_baseline_views_triggers_policies_cron.sql (views, triggers, policies, storage, cron)

## Secrets
No keys or passwords are in these files, and none must ever be committed.
Secrets live in Supabase Vault and in the Edge Function settings.
Vault names the database functions look for: sms_service_key, paystack_secret_key,
arkesel_api_key, arkesel_sender_id, sms_provider.

## Not included yet
Edge Functions code (not exported): dynamic-handler, paystack-webhook, clever-responder,
send-ride-request-sms, verify-otp, pay-daily-fee.
Table data (rows) is never exported here.

## Rule from now on
Every database change gets a new dated file in migrations/ (for example 20261215000001_what_changed.sql).
