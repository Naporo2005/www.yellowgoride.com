
-- YellowGo Ride: baseline schema snapshot of PRODUCTION (ref ygdydzwhtcfuoedyxvjb)
-- Exported 2026-12-10. Part 1 of 3: extensions, types, tables, constraints, indexes, RLS.
-- No secrets are stored in this file.

-- ---------- Extensions ----------
create extension if not exists pg_stat_statements with schema extensions;
create extension if not exists "uuid-ossp" with schema extensions;
create extension if not exists pgcrypto with schema extensions;
create extension if not exists supabase_vault with schema vault;
create extension if not exists postgis with schema public;
create extension if not exists pg_cron;
create extension if not exists pg_net with schema extensions;

-- ---------- Enum types ----------
create type public.account_status as enum ('active', 'suspended', 'pending', 'banned');
create type public.cancel_reason_type as enum ('could_not_agree_price', 'passenger_unavailable', 'driver_unavailable', 'other');
create type public.document_status as enum ('pending', 'approved', 'rejected');
create type public.document_type as enum ('license', 'national_id', 'selfie_with_id', 'vehicle_registration', 'insurance', 'other');
create type public.driver_availability as enum ('online', 'offline', 'on_trip');
create type public.driver_verification_status as enum ('unverified', 'pending', 'verified', 'rejected');
create type public.fee_payment_status as enum ('pending', 'approved', 'rejected');
create type public.notification_type as enum ('ride_update', 'promo', 'account', 'system', 'verification', 'fee_payment');
create type public.report_status as enum ('open', 'under_review', 'resolved', 'dismissed');
create type public.ride_status as enum ('requested', 'accepted', 'driver_arriving', 'in_progress', 'completed', 'cancelled', 'no_driver_found');
create type public.user_role as enum ('passenger', 'driver', 'admin');

-- ---------- Sequences ----------
create sequence if not exists public.driver_code_seq;

-- ---------- Tables ----------
create table public.admin_audit_log (
  id uuid not null default gen_random_uuid(),
  admin_id uuid not null,
  action text not null,
  target_type text not null,
  target_id uuid not null,
  details jsonb not null default '{}'::jsonb,
  created_at timestamp with time zone not null default now()
);

create table public.driver_documents (
  id uuid not null default extensions.uuid_generate_v4(),
  driver_id uuid not null,
  document_type document_type not null,
  file_url text not null,
  status document_status not null default 'pending'::document_status,
  reviewed_by uuid,
  reviewed_at timestamp with time zone,
  uploaded_at timestamp with time zone default now()
);

create table public.driver_fee_payments (
  id uuid not null default extensions.uuid_generate_v4(),
  driver_id uuid not null,
  amount numeric(10,2) not null,
  momo_transaction_reference text,
  payment_date date not null default CURRENT_DATE,
  status fee_payment_status not null default 'pending'::fee_payment_status,
  submitted_at timestamp with time zone default now(),
  reviewed_by uuid,
  reviewed_at timestamp with time zone,
  reviewer_note text
);

create table public.drivers (
  id uuid not null,
  driver_code text not null,
  national_id_number text,
  vehicle_plate_number text not null,
  vehicle_color text,
  vehicle_model text,
  license_number text,
  verification_status driver_verification_status not null default 'pending'::driver_verification_status,
  availability driver_availability not null default 'offline'::driver_availability,
  current_lat double precision,
  current_lng double precision,
  current_location geography(Point,4326),
  rating_avg numeric(3,2) default 0.0,
  total_trips integer default 0,
  created_at timestamp with time zone default now(),
  updated_at timestamp with time zone default now()
);

create table public.favorite_locations (
  id uuid not null default extensions.uuid_generate_v4(),
  passenger_id uuid not null,
  label text not null,
  address text not null,
  lat double precision not null,
  lng double precision not null,
  created_at timestamp with time zone default now()
);

create table public.notifications (
  id uuid not null default extensions.uuid_generate_v4(),
  user_id uuid not null,
  type notification_type not null default 'ride_update'::notification_type,
  title text not null,
  message text not null,
  is_read boolean default false,
  created_at timestamp with time zone default now(),
  body text,
  link_url text
);

create table public.otp_codes (
  id uuid not null default gen_random_uuid(),
  user_id uuid,
  phone_number text not null,
  otp text not null,
  purpose text not null default 'password_reset'::text,
  delivery_method text,
  delivery_status text not null default 'pending'::text,
  delivery_error text,
  attempts integer not null default 0,
  status text not null default 'active'::text,
  created_at timestamp with time zone not null default now(),
  expires_at timestamp with time zone not null,
  used_at timestamp with time zone
);

create table public.passengers (
  id uuid not null,
  home_address text,
  created_at timestamp with time zone default now()
);

create table public.platform_settings (
  key text not null,
  value jsonb not null,
  updated_by uuid,
  updated_at timestamp with time zone default now()
);

create table public.profiles (
  id uuid not null,
  role user_role not null default 'passenger'::user_role,
  full_name text not null,
  phone_number text not null,
  email text,
  avatar_url text,
  status account_status not null default 'active'::account_status,
  dark_mode_pref boolean default false,
  created_at timestamp with time zone default now(),
  updated_at timestamp with time zone default now()
);

create table public.ratings (
  id uuid not null default extensions.uuid_generate_v4(),
  ride_id uuid not null,
  rated_by uuid not null,
  rated_user uuid not null,
  stars integer not null,
  comment text,
  created_at timestamp with time zone default now()
);

create table public.reports (
  id uuid not null default extensions.uuid_generate_v4(),
  ride_id uuid,
  reported_by uuid not null,
  reported_user uuid not null,
  reason text not null,
  details text,
  status report_status not null default 'open'::report_status,
  resolved_by uuid,
  resolved_at timestamp with time zone,
  created_at timestamp with time zone default now()
);

create table public.ride_messages (
  id uuid not null default extensions.uuid_generate_v4(),
  ride_id uuid not null,
  sender_id uuid not null,
  message text not null,
  sent_at timestamp with time zone default now()
);

create table public.rides (
  id uuid not null default extensions.uuid_generate_v4(),
  passenger_id uuid not null,
  driver_id uuid,
  status ride_status not null default 'requested'::ride_status,
  pickup_address text not null,
  pickup_lat double precision not null,
  pickup_lng double precision not null,
  dropoff_address text not null,
  dropoff_lat double precision,
  dropoff_lng double precision,
  distance_km numeric(6,2),
  cancelled_by uuid,
  cancel_reason cancel_reason_type,
  cancel_reason_note text,
  requested_at timestamp with time zone default now(),
  accepted_at timestamp with time zone,
  started_at timestamp with time zone,
  completed_at timestamp with time zone,
  cancelled_at timestamp with time zone,
  search_radius_km integer default 5,
  last_expanded_at timestamp with time zone,
  notified_driver_ids uuid[] default '{}'::uuid[],
  accepted_by uuid
);

create table public.sms_log (
  id uuid not null default gen_random_uuid(),
  phone_number text not null,
  message text not null,
  purpose text,
  delivery_method text,
  status text not null default 'pending'::text,
  error_message text,
  created_at timestamp with time zone not null default now()
);

-- ---------- Primary keys, unique and check constraints ----------
alter table public.admin_audit_log add constraint admin_audit_log_pkey PRIMARY KEY (id);
alter table public.driver_documents add constraint driver_documents_pkey PRIMARY KEY (id);
alter table public.driver_fee_payments add constraint driver_fee_payments_driver_id_payment_date_key UNIQUE (driver_id, payment_date);
alter table public.driver_fee_payments add constraint driver_fee_payments_pkey PRIMARY KEY (id);
alter table public.drivers add constraint drivers_driver_code_key UNIQUE (driver_code);
alter table public.drivers add constraint drivers_national_id_number_key UNIQUE (national_id_number);
alter table public.drivers add constraint drivers_pkey PRIMARY KEY (id);
alter table public.favorite_locations add constraint favorite_locations_pkey PRIMARY KEY (id);
alter table public.notifications add constraint notifications_pkey PRIMARY KEY (id);
alter table public.otp_codes add constraint otp_codes_pkey PRIMARY KEY (id);
alter table public.passengers add constraint passengers_pkey PRIMARY KEY (id);
alter table public.platform_settings add constraint platform_settings_pkey PRIMARY KEY (key);
alter table public.profiles add constraint profiles_email_key UNIQUE (email);
alter table public.profiles add constraint profiles_phone_number_key UNIQUE (phone_number);
alter table public.profiles add constraint profiles_pkey PRIMARY KEY (id);
alter table public.ratings add constraint ratings_pkey PRIMARY KEY (id);
alter table public.ratings add constraint ratings_ride_id_rated_by_key UNIQUE (ride_id, rated_by);
alter table public.ratings add constraint ratings_stars_check CHECK (((stars >= 1) AND (stars <= 5)));
alter table public.reports add constraint reports_pkey PRIMARY KEY (id);
alter table public.ride_messages add constraint ride_messages_pkey PRIMARY KEY (id);
alter table public.rides add constraint rides_pkey PRIMARY KEY (id);
alter table public.sms_log add constraint sms_log_pkey PRIMARY KEY (id);

-- ---------- Foreign keys ----------
alter table public.driver_documents add constraint driver_documents_driver_id_fkey FOREIGN KEY (driver_id) REFERENCES drivers(id) ON DELETE CASCADE;
alter table public.driver_documents add constraint driver_documents_reviewed_by_fkey FOREIGN KEY (reviewed_by) REFERENCES profiles(id);
alter table public.driver_fee_payments add constraint driver_fee_payments_driver_id_fkey FOREIGN KEY (driver_id) REFERENCES drivers(id) ON DELETE CASCADE;
alter table public.driver_fee_payments add constraint driver_fee_payments_reviewed_by_fkey FOREIGN KEY (reviewed_by) REFERENCES profiles(id);
alter table public.drivers add constraint drivers_id_fkey FOREIGN KEY (id) REFERENCES profiles(id) ON DELETE CASCADE;
alter table public.favorite_locations add constraint favorite_locations_passenger_id_fkey FOREIGN KEY (passenger_id) REFERENCES passengers(id) ON DELETE CASCADE;
alter table public.notifications add constraint notifications_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE;
alter table public.otp_codes add constraint otp_codes_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE;
alter table public.passengers add constraint passengers_id_fkey FOREIGN KEY (id) REFERENCES profiles(id) ON DELETE CASCADE;
alter table public.platform_settings add constraint platform_settings_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES profiles(id);
alter table public.profiles add constraint profiles_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE;
alter table public.ratings add constraint ratings_rated_by_fkey FOREIGN KEY (rated_by) REFERENCES profiles(id);
alter table public.ratings add constraint ratings_rated_user_fkey FOREIGN KEY (rated_user) REFERENCES profiles(id);
alter table public.ratings add constraint ratings_ride_id_fkey FOREIGN KEY (ride_id) REFERENCES rides(id) ON DELETE CASCADE;
alter table public.reports add constraint reports_reported_by_fkey FOREIGN KEY (reported_by) REFERENCES profiles(id);
alter table public.reports add constraint reports_reported_user_fkey FOREIGN KEY (reported_user) REFERENCES profiles(id);
alter table public.reports add constraint reports_resolved_by_fkey FOREIGN KEY (resolved_by) REFERENCES profiles(id);
alter table public.reports add constraint reports_ride_id_fkey FOREIGN KEY (ride_id) REFERENCES rides(id);
alter table public.ride_messages add constraint ride_messages_ride_id_fkey FOREIGN KEY (ride_id) REFERENCES rides(id) ON DELETE CASCADE;
alter table public.ride_messages add constraint ride_messages_sender_id_fkey FOREIGN KEY (sender_id) REFERENCES profiles(id);
alter table public.rides add constraint rides_accepted_by_fkey FOREIGN KEY (accepted_by) REFERENCES drivers(id);
alter table public.rides add constraint rides_cancelled_by_fkey FOREIGN KEY (cancelled_by) REFERENCES profiles(id);
alter table public.rides add constraint rides_driver_id_fkey FOREIGN KEY (driver_id) REFERENCES drivers(id);
alter table public.rides add constraint rides_passenger_id_fkey FOREIGN KEY (passenger_id) REFERENCES passengers(id);

-- ---------- Indexes ----------
CREATE INDEX admin_audit_log_created_idx ON public.admin_audit_log USING btree (created_at DESC);
CREATE INDEX admin_audit_log_target_idx ON public.admin_audit_log USING btree (target_type, target_id);
CREATE INDEX idx_drivers_availability ON public.drivers USING btree (availability);
CREATE INDEX idx_drivers_location ON public.drivers USING gist (current_location);
CREATE INDEX idx_drivers_national_id ON public.drivers USING btree (national_id_number);
CREATE INDEX idx_fee_payments_driver_date ON public.driver_fee_payments USING btree (driver_id, payment_date);
CREATE INDEX idx_notifications_user ON public.notifications USING btree (user_id, created_at DESC);
CREATE INDEX idx_otp_codes_phone ON public.otp_codes USING btree (phone_number);
CREATE INDEX idx_otp_codes_user ON public.otp_codes USING btree (user_id);
CREATE INDEX idx_rides_driver ON public.rides USING btree (driver_id);
CREATE INDEX idx_rides_passenger ON public.rides USING btree (passenger_id);
CREATE INDEX idx_rides_status ON public.rides USING btree (status);
CREATE UNIQUE INDEX uq_fee_payment_reference ON public.driver_fee_payments USING btree (momo_transaction_reference) WHERE (momo_transaction_reference IS NOT NULL);

-- ---------- Row level security ----------
alter table public.admin_audit_log enable row level security;
alter table public.driver_documents enable row level security;
alter table public.driver_fee_payments enable row level security;
alter table public.drivers enable row level security;
alter table public.favorite_locations enable row level security;
alter table public.notifications enable row level security;
alter table public.otp_codes enable row level security;
alter table public.passengers enable row level security;
alter table public.platform_settings enable row level security;
alter table public.profiles enable row level security;
alter table public.ratings enable row level security;
alter table public.reports enable row level security;
alter table public.ride_messages enable row level security;
alter table public.rides enable row level security;
alter table public.sms_log enable row level security;
