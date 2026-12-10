-- YellowGo Ride: baseline snapshot of PRODUCTION (exported 2026-12-10). Part 3 of 3.
-- Views, triggers, row level security policies, special grants, storage, scheduled jobs.
-- No secrets are stored in this file.

-- ---------- Views ----------
create or replace view public.driver_fee_status_today with (security_invoker=false) as
 SELECT d.id AS driver_id,
    COALESCE((fp.status = 'approved'::fee_payment_status), false) AS is_cleared_today,
    fp.status AS today_payment_status,
    fp.payment_date
   FROM (drivers d
     LEFT JOIN driver_fee_payments fp ON (((fp.driver_id = d.id) AND (fp.payment_date = CURRENT_DATE))));

create or replace view public.nearby_available_drivers with (security_invoker=false) as
 SELECT d.id,
    p.full_name,
    d.driver_code,
    d.vehicle_plate_number,
    d.vehicle_color,
    d.rating_avg,
    d.current_lat,
    d.current_lng
   FROM ((drivers d
     JOIN profiles p ON ((p.id = d.id)))
     JOIN driver_fee_status_today fs ON ((fs.driver_id = d.id)))
  WHERE ((d.availability = 'online'::driver_availability) AND (d.verification_status = 'verified'::driver_verification_status) AND (p.status = 'active'::account_status) AND (fs.is_cleared_today = true));

-- ---------- Triggers ----------
CREATE TRIGGER trg_profiles_updated BEFORE UPDATE ON public.profiles FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_drivers_updated BEFORE UPDATE ON public.drivers FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_enforce_fee_clearance BEFORE UPDATE ON public.drivers FOR EACH ROW EXECUTE FUNCTION enforce_fee_clearance_before_online();
CREATE TRIGGER trg_update_driver_rating_avg AFTER INSERT OR UPDATE ON public.ratings FOR EACH ROW EXECUTE FUNCTION update_driver_rating_avg();
CREATE TRIGGER trg_sync_driver_current_location BEFORE INSERT OR UPDATE OF current_lat, current_lng ON public.drivers FOR EACH ROW EXECUTE FUNCTION sync_driver_current_location();
CREATE TRIGGER trg_guard_profiles BEFORE INSERT OR UPDATE ON public.profiles FOR EACH ROW EXECUTE FUNCTION guard_profiles();
CREATE TRIGGER trg_guard_drivers BEFORE INSERT OR UPDATE ON public.drivers FOR EACH ROW EXECUTE FUNCTION guard_drivers();
CREATE TRIGGER trg_guard_fee_payments BEFORE INSERT OR UPDATE ON public.driver_fee_payments FOR EACH ROW EXECUTE FUNCTION guard_fee_payments();
CREATE TRIGGER trg_guard_driver_documents BEFORE INSERT OR UPDATE ON public.driver_documents FOR EACH ROW EXECUTE FUNCTION guard_driver_documents();
CREATE TRIGGER trg_notify_new_ride_sms AFTER INSERT ON public.rides FOR EACH ROW WHEN ((new.status = 'requested'::ride_status)) EXECUTE FUNCTION notify_new_ride_sms();

-- Signup trigger on the auth schema
CREATE TRIGGER on_auth_user_created AFTER INSERT ON auth.users FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

-- ---------- Special grants ----------
-- Drivers may only update these columns of their own row (verification_status is NOT included).
revoke update on public.drivers from anon, authenticated;
grant update (current_lat, current_lng, license_number, national_id_number, vehicle_color, vehicle_model, vehicle_plate_number) on public.drivers to authenticated;
-- Admin audit log: read-only for logged-in users (the policy limits it to admins).
revoke all on public.admin_audit_log from anon, authenticated;
grant select on public.admin_audit_log to authenticated;

-- ---------- Row level security policies (public schema) ----------
create policy "admins read audit log" on public.admin_audit_log as PERMISSIVE for SELECT to authenticated using (is_admin());

create policy "Admins read documents" on public.driver_documents as PERMISSIVE for SELECT to public using (is_admin());
create policy "Driver manages own documents" on public.driver_documents as PERMISSIVE for ALL to public using ((EXISTS ( SELECT 1 FROM drivers d WHERE ((d.id = driver_documents.driver_id) AND (d.id = auth.uid())))));

create policy "Admins read fee payments" on public.driver_fee_payments as PERMISSIVE for SELECT to public using (is_admin());
create policy "Driver reads own fee payments" on public.driver_fee_payments as PERMISSIVE for SELECT to public using ((driver_id = auth.uid()));

create policy "Admins read drivers" on public.drivers as PERMISSIVE for SELECT to public using (is_admin());
create policy "Drivers read own row" on public.drivers as PERMISSIVE for SELECT to public using ((auth.uid() = id));
create policy "Drivers update own row" on public.drivers as PERMISSIVE for UPDATE to public using ((auth.uid() = id)) with check ((auth.uid() = id));
create policy "Ride participants can view matched driver row" on public.drivers as PERMISSIVE for SELECT to public using ((EXISTS ( SELECT 1 FROM rides r WHERE ((r.driver_id = drivers.id) AND (r.passenger_id = auth.uid())))));

create policy "Passenger manages own favorites" on public.favorite_locations as PERMISSIVE for ALL to public using ((passenger_id = auth.uid()));

create policy "Users can update their own notifications" on public.notifications as PERMISSIVE for UPDATE to public using ((auth.uid() = user_id));
create policy "Users can view their own notifications" on public.notifications as PERMISSIVE for SELECT to public using ((auth.uid() = user_id));
create policy "Users see own notifications" on public.notifications as PERMISSIVE for SELECT to public using ((auth.uid() = user_id));

create policy "Admins manage all passengers" on public.passengers as PERMISSIVE for ALL to public using (is_admin());
create policy "Driver can view matched passenger" on public.passengers as PERMISSIVE for SELECT to public using ((EXISTS ( SELECT 1 FROM rides r WHERE ((r.passenger_id = passengers.id) AND (r.driver_id = auth.uid())))));
create policy "Passenger manages own row" on public.passengers as PERMISSIVE for ALL to public using ((id = auth.uid()));

create policy "Admins manage settings" on public.platform_settings as PERMISSIVE for ALL to public using (is_admin());
create policy "Any logged-in user can view settings" on public.platform_settings as PERMISSIVE for SELECT to public using ((auth.uid() IS NOT NULL));

create policy "Ride participants can view each other's profile" on public.profiles as PERMISSIVE for SELECT to public using ((EXISTS ( SELECT 1 FROM rides r WHERE (((r.passenger_id = auth.uid()) AND (r.driver_id = profiles.id)) OR ((r.driver_id = auth.uid()) AND (r.passenger_id = profiles.id))))));
create policy "Users can update own profile" on public.profiles as PERMISSIVE for UPDATE to public using ((auth.uid() = id));
create policy "Users can view own profile" on public.profiles as PERMISSIVE for SELECT to public using (((auth.uid() = id) OR is_admin()));

create policy "Admins manage all ratings" on public.ratings as PERMISSIVE for ALL to public using (is_admin());
create policy "Users can view ratings they gave or received" on public.ratings as PERMISSIVE for SELECT to public using (((rated_by = auth.uid()) OR (rated_user = auth.uid())));

create policy "Admins read reports" on public.reports as PERMISSIVE for SELECT to public using (is_admin());
create policy "Users can view reports they filed or were named in" on public.reports as PERMISSIVE for SELECT to public using (((reported_by = auth.uid()) OR (reported_user = auth.uid())));

create policy "Ride participants see messages" on public.ride_messages as PERMISSIVE for SELECT to public using ((EXISTS ( SELECT 1 FROM rides r WHERE ((r.id = ride_messages.ride_id) AND ((r.passenger_id = auth.uid()) OR (r.driver_id = auth.uid()))))));
create policy "Ride participants send messages" on public.ride_messages as PERMISSIVE for INSERT to public with check ((EXISTS ( SELECT 1 FROM rides r WHERE ((r.id = ride_messages.ride_id) AND ((r.passenger_id = auth.uid()) OR (r.driver_id = auth.uid()))))));

create policy "Admins manage all rides" on public.rides as PERMISSIVE for ALL to public using (is_admin());
create policy "Nearby online drivers can view open requests" on public.rides as PERMISSIVE for SELECT to public using (((status = 'requested'::ride_status) AND (driver_id IS NULL) AND driver_can_see_open_ride(pickup_lat, pickup_lng, requested_at)));
create policy "Passenger sees own rides" on public.rides as PERMISSIVE for SELECT to public using (((auth.uid() = passenger_id) OR (auth.uid() = driver_id)));

create policy "Admins can view sms_log" on public.sms_log as PERMISSIVE for SELECT to authenticated using ((EXISTS ( SELECT 1 FROM profiles WHERE ((profiles.id = auth.uid()) AND (profiles.role = 'admin'::user_role)))));

-- ---------- Storage buckets and policies ----------
insert into storage.buckets (id, name, public) values ('avatars', 'avatars', true) on conflict (id) do nothing;
insert into storage.buckets (id, name, public) values ('driver-documents', 'driver-documents', false) on conflict (id) do nothing;

create policy "Admins can view all driver documents" on storage.objects as PERMISSIVE for SELECT to public using (((bucket_id = 'driver-documents'::text) AND is_admin()));
create policy "Anyone can view avatars" on storage.objects as PERMISSIVE for SELECT to public using ((bucket_id = 'avatars'::text));
create policy "Drivers can upload their own documents" on storage.objects as PERMISSIVE for INSERT to public with check (((bucket_id = 'driver-documents'::text) AND ((storage.foldername(name))[1] = (auth.uid())::text)));
create policy "Drivers can view their own documents" on storage.objects as PERMISSIVE for SELECT to public using (((bucket_id = 'driver-documents'::text) AND ((storage.foldername(name))[1] = (auth.uid())::text)));
create policy "Users can upload their own avatar" on storage.objects as PERMISSIVE for INSERT to public with check (((bucket_id = 'avatars'::text) AND ((storage.foldername(name))[1] = (auth.uid())::text)));

-- ---------- Scheduled jobs (pg_cron) ----------
select cron.schedule('expire-stale-rides', '* * * * *', 'select public.expire_stale_rides();');
select cron.schedule('expand-ride-radius', '20 seconds', 'select expand_pending_ride_radius();');
