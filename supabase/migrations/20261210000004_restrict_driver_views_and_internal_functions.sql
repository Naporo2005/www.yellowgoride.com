-- YellowGo Ride: applied to PRODUCTION on 2026-12-10.
-- Closes public access to the live driver list and to internal functions.
-- Note: the cron job "expand-ride-radius" exists but is currently inactive (ride-alert SMS is off).

-- Nobody outside the system needs the live driver list view.
revoke all on public.nearby_available_drivers from anon, authenticated;

-- Fee status view: not for logged-out users; logged-in users only see rows their own access rules allow.
revoke all on public.driver_fee_status_today from anon;
alter view public.driver_fee_status_today set (security_invoker = true);

-- Internal functions: only the system (service role / cron) may run them.
revoke execute on function public.append_notified_drivers(uuid, uuid[]) from public, anon, authenticated;
revoke execute on function public.expand_pending_ride_radius() from public, anon, authenticated;
revoke execute on function public.notify_new_ride_sms() from public, anon, authenticated;
revoke execute on function public.find_nearby_drivers(uuid, integer) from public, anon, authenticated;
