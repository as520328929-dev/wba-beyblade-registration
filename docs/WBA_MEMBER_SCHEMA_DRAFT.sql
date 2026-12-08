-- WBA member-system schema draft
-- Target: feature branch review only. DO NOT run against production until reviewed.
-- Assumptions verified in the current project:
--   public.is_wba_admin() exists.
--   public.signups.id and public.signups.event_id are UUIDs.
--   public.signups currently has no member_id column.
-- This draft preserves anonymous signup while revising the existing signup RPC to attach authenticated member IDs only when a member profile exists.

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

-- Maintain profile timestamps server-side.
create or replace function public.set_player_profile_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

revoke all on function public.set_player_profile_updated_at() from public, anon, authenticated;

drop trigger if exists player_profiles_set_updated_at on public.player_profiles;
create trigger player_profiles_set_updated_at
before update on public.player_profiles
for each row execute function public.set_player_profile_updated_at();


create index if not exists signups_member_id_idx on public.signups(member_id);

create table if not exists public.seasons (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  status text not null default 'scheduled'
    check (status in ('scheduled', 'active', 'pending_settlement', 'archived')),
  settled_at timestamptz,
  created_at timestamptz not null default now(),
  constraint seasons_valid_window check (ends_at > starts_at)
);

create or replace function public.set_season_end_date()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.ends_at = new.starts_at + interval '30 days';
  return new;
end;
$$;

revoke all on function public.set_season_end_date() from public, anon, authenticated;

drop trigger if exists seasons_set_end_date on public.seasons;
create trigger seasons_set_end_date
before insert or update of starts_at on public.seasons
for each row execute function public.set_season_end_date();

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

alter table public.player_profiles enable row level security;
alter table public.seasons enable row level security;
alter table public.competition_results enable row level security;
alter table public.member_points enable row level security;

-- Explicit API grants; RLS below remains the row-level security boundary.
grant select, insert, update on public.player_profiles to authenticated;
grant select on public.seasons to anon, authenticated;
grant insert, update, delete on public.seasons to authenticated;
grant select, insert, update, delete on public.competition_results to authenticated;
grant select on public.signups to authenticated;
grant select, insert, update, delete on public.member_points to authenticated;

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

drop policy if exists "Members read own signups" on public.signups;
create policy "Members read own signups"
  on public.signups for select to authenticated
  using ((select auth.uid()) = member_id);


-- Public leaderboard exposes only display nickname and aggregate points.
-- A materialized view stores only the public aggregate, avoiding a SECURITY DEFINER view.
create materialized view public.member_top24 as
select
  row_number() over (order by sum(mp.points) desc, min(lower(pp.nickname)))::integer as rank,
  pp.nickname,
  sum(mp.points)::integer as points
from public.member_points mp
join public.player_profiles pp on pp.user_id = mp.member_id
join public.seasons s on s.id = mp.season_id
where s.status = 'active'
group by pp.user_id, pp.nickname
order by sum(mp.points) desc, min(lower(pp.nickname))
limit 32;

grant select on public.member_top24 to anon, authenticated;

create or replace function public.refresh_member_leaderboard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  refresh materialized view public.member_top24;
  return null;
end;
$$;

revoke all on function public.refresh_member_leaderboard() from public, anon, authenticated;

create trigger refresh_member_leaderboard_after_points
after insert or update or delete on public.member_points
for each statement execute function public.refresh_member_leaderboard();

-- The member_id on signups is deliberately not directly writable by clients.
-- Bind it only inside the SECURITY DEFINER signup RPC below; never accept member_id from the browser.
revoke update (member_id) on public.signups from anon, authenticated;


-- Preserve anonymous registration; bind only the authenticated user's own account
-- after they have completed a member profile. The browser cannot supply member_id.
create or replace function public.submit_wba_signup(
  p_event_id uuid,
  p_player_name text,
  p_phone text default null,
  p_team text default null,
  p_note text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_event public.events%rowtype;
  v_signup_id uuid;
  v_name text := nullif(btrim(coalesce(p_player_name, '')), '');
  v_member_id uuid := auth.uid();
begin
  if v_name is null then raise exception '請輸入選手暱稱'; end if;

  if v_member_id is not null and not exists (
    select 1 from public.player_profiles pp where pp.user_id = v_member_id
  ) then
    v_member_id := null;
  end if;

  select * into v_event from public.events where id = p_event_id for update;
  if not found or v_event.published is distinct from true or v_event.status <> 'open' then
    raise exception '此場次目前未開放報名'; end if;
  if v_event.limit_count is not null and coalesce(v_event.signup_count, 0) >= v_event.limit_count then
    raise exception '此場次名額已滿'; end if;
  if exists (select 1 from public.signups where event_id = p_event_id and lower(btrim(player_name)) = lower(v_name)) then
    raise exception 'duplicate_nickname'; end if;

  insert into public.signups(event_id, player_name, phone, nickname, team, note, member_id)
  values (p_event_id, v_name, nullif(btrim(coalesce(p_phone, '')), ''), null,
          nullif(btrim(coalesce(p_team, '')), ''), nullif(btrim(coalesce(p_note, '')), ''), v_member_id)
  returning id into v_signup_id;
  return v_signup_id;
end;
$function$;

revoke all on function public.submit_wba_signup(uuid, text, text, text, text) from public;
grant execute on function public.submit_wba_signup(uuid, text, text, text, text) to anon, authenticated;

commit;
