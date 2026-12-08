-- WBA member-system schema draft
-- Target: feature branch review only. DO NOT run against production until reviewed.
-- Assumptions verified in the current project:
--   public.is_wba_admin() exists.
--   public.signups.id and public.signups.event_id are UUIDs.
--   public.signups currently has no member_id column.
-- This draft intentionally does not alter existing signup RPCs or public signup policies.

begin;

create table if not exists public.player_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  nickname text not null,
  nickname_normalized text generated always as (lower(btrim(nickname))) stored,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint player_profiles_nickname_not_blank check (btrim(nickname) <> ''),
  constraint player_profiles_nickname_length check (char_length(btrim(nickname)) between 1 and 24),
  constraint player_profiles_nickname_unique unique (nickname_normalized)
);

alter table public.signups
  add column if not exists member_id uuid references auth.users(id) on delete set null;

create index if not exists signups_member_id_idx on public.signups(member_id);

create table if not exists public.seasons (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  starts_at timestamptz not null,
  ends_at timestamptz generated always as (starts_at + interval '30 days') stored,
  status text not null default 'scheduled'
    check (status in ('scheduled', 'active', 'pending_settlement', 'archived')),
  settled_at timestamptz,
  created_at timestamptz not null default now(),
  constraint seasons_valid_window check (ends_at > starts_at)
);

create unique index if not exists seasons_one_active_idx
  on public.seasons ((status))
  where status = 'active';

create table if not exists public.competition_results (
  id uuid primary key default gen_random_uuid(),
  season_id uuid not null references public.seasons(id) on delete restrict,
  event_id uuid not null references public.events(id) on delete restrict,
  member_id uuid not null references auth.users(id) on delete restrict,
  placement integer not null check (placement > 0),
  points integer not null default 0 check (points >= 0),
  approved_by uuid references auth.users(id) on delete set null,
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  constraint competition_results_one_member_per_event unique (event_id, member_id)
);

create table if not exists public.member_points (
  id uuid primary key default gen_random_uuid(),
  season_id uuid not null references public.seasons(id) on delete restrict,
  member_id uuid not null references auth.users(id) on delete restrict,
  event_id uuid not null references public.events(id) on delete restrict,
  result_id uuid not null unique references public.competition_results(id) on delete restrict,
  points integer not null check (points >= 0),
  created_at timestamptz not null default now()
);

create index if not exists member_points_season_member_idx
  on public.member_points(season_id, member_id);

create table if not exists public.signup_claim_requests (
  id uuid primary key default gen_random_uuid(),
  member_id uuid not null references auth.users(id) on delete cascade,
  signup_id uuid not null references public.signups(id) on delete restrict,
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'rejected')),
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  constraint signup_claim_requests_member_signup_unique unique (member_id, signup_id)
);

alter table public.player_profiles enable row level security;
alter table public.seasons enable row level security;
alter table public.competition_results enable row level security;
alter table public.member_points enable row level security;
alter table public.signup_claim_requests enable row level security;

-- Explicit API grants; RLS below remains the row-level security boundary.
grant select, insert, update on public.player_profiles to authenticated;
grant select on public.seasons to anon, authenticated;
grant select on public.competition_results to authenticated;
grant select on public.member_points to authenticated;
grant select, insert on public.signup_claim_requests to authenticated;
grant select, update on public.signup_claim_requests to authenticated;

drop policy if exists "Members read own profile" on public.player_profiles;
create policy "Members read own profile"
  on public.player_profiles for select to authenticated
  using ((select auth.uid()) = user_id);

drop policy if exists "Members create own profile" on public.player_profiles;
create policy "Members create own profile"
  on public.player_profiles for insert to authenticated
  with check ((select auth.uid()) = user_id);

drop policy if exists "Members update own profile" on public.player_profiles;
create policy "Members update own profile"
  on public.player_profiles for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

drop policy if exists "Admins manage player profiles" on public.player_profiles;
create policy "Admins manage player profiles"
  on public.player_profiles for all to authenticated
  using (public.is_wba_admin())
  with check (public.is_wba_admin());

drop policy if exists "Anyone reads season calendar" on public.seasons;
create policy "Anyone reads season calendar"
  on public.seasons for select to anon, authenticated
  using (status in ('active', 'archived', 'pending_settlement'));

drop policy if exists "Admins manage seasons" on public.seasons;
create policy "Admins manage seasons"
  on public.seasons for all to authenticated
  using (public.is_wba_admin())
  with check (public.is_wba_admin());

drop policy if exists "Members read own competition results" on public.competition_results;
create policy "Members read own competition results"
  on public.competition_results for select to authenticated
  using ((select auth.uid()) = member_id);

drop policy if exists "Admins manage competition results" on public.competition_results;
create policy "Admins manage competition results"
  on public.competition_results for all to authenticated
  using (public.is_wba_admin())
  with check (public.is_wba_admin());

drop policy if exists "Members read own points" on public.member_points;
create policy "Members read own points"
  on public.member_points for select to authenticated
  using ((select auth.uid()) = member_id);

drop policy if exists "Admins manage member points" on public.member_points;
create policy "Admins manage member points"
  on public.member_points for all to authenticated
  using (public.is_wba_admin())
  with check (public.is_wba_admin());

drop policy if exists "Members read own claim requests" on public.signup_claim_requests;
create policy "Members read own claim requests"
  on public.signup_claim_requests for select to authenticated
  using ((select auth.uid()) = member_id);

drop policy if exists "Members submit own claim requests" on public.signup_claim_requests;
create policy "Members submit own claim requests"
  on public.signup_claim_requests for insert to authenticated
  with check ((select auth.uid()) = member_id and status = 'pending'
    and reviewed_by is null and reviewed_at is null);

drop policy if exists "Admins review claim requests" on public.signup_claim_requests;
create policy "Admins review claim requests"
  on public.signup_claim_requests for update to authenticated
  using (public.is_wba_admin())
  with check (public.is_wba_admin());

drop policy if exists "Admins read all claim requests" on public.signup_claim_requests;
create policy "Admins read all claim requests"
  on public.signup_claim_requests for select to authenticated
  using (public.is_wba_admin());

-- The member_id on signups is deliberately not directly writable by clients.
-- Bind it only in a separately reviewed signup RPC after the profile/auth flow is implemented.
revoke update (member_id) on public.signups from anon, authenticated;

commit;
