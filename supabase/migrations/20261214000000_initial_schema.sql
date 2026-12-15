-- Calorie Tool: initial schema.
-- Five tables, all scoped to one household by row-level security.

create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------

create table public.households (
  id uuid primary key default gen_random_uuid(),
  join_code_hash text not null,
  timezone text not null default 'America/New_York',
  day_start time not null default '06:00',
  day_end time not null default '21:00',
  calorie_target integer not null default 2000 check (calorie_target > 0),
  protein_target_g integer check (protein_target_g is null or protein_target_g > 0),
  created_at timestamptz not null default now(),
  constraint households_day_window check (day_end > day_start)
);

create table public.members (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households (id) on delete cascade,
  auth_user_id uuid not null unique references auth.users (id) on delete cascade,
  display_name text not null check (length(trim(display_name)) > 0),
  role text not null check (role in ('tracked', 'supporter')),
  created_at timestamptz not null default now()
);

create index members_household_id_idx on public.members (household_id);

create table public.entries (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households (id) on delete cascade,
  logged_by uuid references public.members (id) on delete set null,
  eaten_at timestamptz not null default now(),
  description text not null default '',
  source text not null check (source in ('text', 'voice', 'photo')),
  calories integer check (calories is null or calories >= 0),
  protein_g numeric(6, 1) check (protein_g is null or protein_g >= 0),
  carbs_g numeric(6, 1) check (carbs_g is null or carbs_g >= 0),
  fat_g numeric(6, 1) check (fat_g is null or fat_g >= 0),
  items jsonb not null default '[]'::jsonb,
  status text not null default 'estimating' check (status in ('estimating', 'ready', 'failed')),
  edited_manually boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index entries_household_eaten_at_idx on public.entries (household_id, eaten_at);

create table public.device_tokens (
  member_id uuid not null references public.members (id) on delete cascade,
  apns_token text not null,
  environment text not null default 'sandbox' check (environment in ('sandbox', 'production')),
  updated_at timestamptz not null default now(),
  primary key (member_id, apns_token)
);

create table public.nudges (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households (id) on delete cascade,
  local_date date not null,
  checkpoint time not null,
  sent_at timestamptz not null default now(),
  calories_at_send integer not null,
  expected_at_send integer not null,
  unique (household_id, local_date, checkpoint)
);

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

-- The household of the signed-in phone. SECURITY DEFINER so policies on
-- `members` can call it without recursing into themselves.
create function public.current_household_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select household_id from public.members where auth_user_id = (select auth.uid())
$$;

create function public.current_member_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select id from public.members where auth_user_id = (select auth.uid())
$$;

revoke all on function public.current_household_id() from public, anon;
revoke all on function public.current_member_id() from public, anon;
grant execute on function public.current_household_id() to authenticated, service_role;
grant execute on function public.current_member_id() to authenticated, service_role;

create function public.touch_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create trigger entries_touch_updated_at
  before update on public.entries
  for each row execute function public.touch_updated_at();

-- ---------------------------------------------------------------------------
-- Row-level security
-- ---------------------------------------------------------------------------

alter table public.households enable row level security;
alter table public.members enable row level security;
alter table public.entries enable row level security;
alter table public.device_tokens enable row level security;
alter table public.nudges enable row level security;

-- Signed-out clients get nothing. Rows are created for a phone only by the
-- `join` Edge Function (service role) after it checks the household code.
revoke all on public.households, public.members, public.entries,
  public.device_tokens, public.nudges from anon;
revoke all on public.households, public.members, public.entries,
  public.device_tokens, public.nudges from authenticated;

-- households: members read their household and edit its settings only.
grant select (id, timezone, day_start, day_end, calorie_target, protein_target_g, created_at)
  on public.households to authenticated;
grant update (timezone, day_start, day_end, calorie_target, protein_target_g)
  on public.households to authenticated;

create policy households_select on public.households
  for select to authenticated
  using (id = (select public.current_household_id()));

create policy households_update on public.households
  for update to authenticated
  using (id = (select public.current_household_id()))
  with check (id = (select public.current_household_id()));

-- members: see everyone in the household, edit only your own name and role.
grant select on public.members to authenticated;
grant update (display_name, role) on public.members to authenticated;

create policy members_select on public.members
  for select to authenticated
  using (household_id = (select public.current_household_id()));

create policy members_update_self on public.members
  for update to authenticated
  using (auth_user_id = (select auth.uid()))
  with check (auth_user_id = (select auth.uid()));

-- entries: either person can add, edit or delete anything in the household.
grant select, insert, update, delete on public.entries to authenticated;

create policy entries_select on public.entries
  for select to authenticated
  using (household_id = (select public.current_household_id()));

create policy entries_insert on public.entries
  for insert to authenticated
  with check (household_id = (select public.current_household_id()));

create policy entries_update on public.entries
  for update to authenticated
  using (household_id = (select public.current_household_id()))
  with check (household_id = (select public.current_household_id()));

create policy entries_delete on public.entries
  for delete to authenticated
  using (household_id = (select public.current_household_id()));

-- device_tokens: each phone manages its own tokens.
grant select, insert, update, delete on public.device_tokens to authenticated;

create policy device_tokens_all on public.device_tokens
  for all to authenticated
  using (member_id = (select public.current_member_id()))
  with check (member_id = (select public.current_member_id()));

-- nudges: read-only for members; written by the nudge-tick function.
grant select on public.nudges to authenticated;

create policy nudges_select on public.nudges
  for select to authenticated
  using (household_id = (select public.current_household_id()));

-- ---------------------------------------------------------------------------
-- History: one row per local day that has entries.
-- A day is a calendar date in the household time zone.
-- SECURITY INVOKER, so row-level security still applies.
-- ---------------------------------------------------------------------------

create function public.day_summaries()
returns table (
  local_date date,
  calories integer,
  protein_g numeric,
  carbs_g numeric,
  fat_g numeric,
  entry_count integer
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    (e.eaten_at at time zone h.timezone)::date as local_date,
    coalesce(sum(e.calories), 0)::integer as calories,
    coalesce(sum(e.protein_g), 0) as protein_g,
    coalesce(sum(e.carbs_g), 0) as carbs_g,
    coalesce(sum(e.fat_g), 0) as fat_g,
    count(*)::integer as entry_count
  from public.entries e
  join public.households h on h.id = e.household_id
  group by 1
  order by 1 desc
$$;

revoke all on function public.day_summaries() from public, anon;
grant execute on function public.day_summaries() to authenticated;

-- ---------------------------------------------------------------------------
-- Realtime: both phones see the same day, live.
-- ---------------------------------------------------------------------------

alter table public.entries replica identity full;
alter publication supabase_realtime add table public.entries;
alter publication supabase_realtime add table public.households;
