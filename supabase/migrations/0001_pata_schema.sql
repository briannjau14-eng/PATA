-- PATA MVP database schema (Supabase PostgreSQL)
create extension if not exists pgcrypto;
do $$ begin
  create type public.pata_role as enum ('user','seller','admin');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.pata_reward_kind as enum ('cash','physical');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.pata_quest_status as enum ('draft','scheduled','live','paused','completed','cancelled');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.pata_claim_status as enum ('reserved','checked_in','verified','rejected','expired','rewarded');
exception when duplicate_object then null; end $$;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default 'PATA User',
  phone text unique,
  role public.pata_role not null default 'user',
  country_code char(2) not null default 'TZ',
  created_at timestamptz not null default now()
);
create table if not exists public.businesses (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id),
  name text not null,
  description text,
  phone text,
  address text,
  city text not null default 'Dar es Salaam',
  latitude double precision,
  longitude double precision,
  verified_at timestamptz,
  created_at timestamptz not null default now()
);
create table if not exists public.listings (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id),
  title text not null,
  description text,
  price_tzs bigint check (price_tzs is null or price_tzs >= 0),
  image_url text,
  status text not null default 'draft' check (status in ('draft','published','paused','archived')),
  created_at timestamptz not null default now()
);
create table if not exists public.quests (
  id uuid primary key default gen_random_uuid(),
  business_id uuid references public.businesses(id),
  created_by uuid not null references public.profiles(id),
  title text not null,
  description text not null,
  reward_kind public.pata_reward_kind not null,
  reward_value_tzs bigint check (reward_value_tzs is null or reward_value_tzs > 0),
  reward_title text,
  total_slots integer not null check (total_slots > 0),
  claimed_slots integer not null default 0 check (claimed_slots >= 0 and claimed_slots <= total_slots),
  reward_budget_tzs bigint not null check (reward_budget_tzs >= 0),
  reserved_budget_tzs bigint not null default 0 check (reserved_budget_tzs >= 0),
  city text not null default 'Dar es Salaam',
  address text,
  latitude double precision,
  longitude double precision,
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  status public.pata_quest_status not null default 'draft',
  created_at timestamptz not null default now(),
  check (ends_at > starts_at),
  check (reward_kind <> 'cash' or reward_value_tzs is not null)
);
create table if not exists public.quest_claims (
  id uuid primary key default gen_random_uuid(),
  quest_id uuid not null references public.quests(id),
  user_id uuid not null references public.profiles(id),
  status public.pata_claim_status not null default 'reserved',
  claim_code text not null unique default upper(encode(gen_random_bytes(5),'hex')),
  reserved_at timestamptz not null default now(),
  reservation_expires_at timestamptz not null default now() + interval '30 minutes',
  checked_in_at timestamptz,
  verified_at timestamptz,
  unique (quest_id,user_id)
);
create table if not exists public.reward_wallets (
  user_id uuid primary key references public.profiles(id),
  available_tzs bigint not null default 0 check (available_tzs >= 0),
  updated_at timestamptz not null default now()
);
create table if not exists public.reward_transactions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id),
  quest_id uuid references public.quests(id),
  claim_id uuid references public.quest_claims(id),
  direction text not null check (direction in ('credit','debit','refund','adjustment')),
  amount_tzs bigint not null check (amount_tzs > 0),
  currency char(3) not null default 'TZS',
  idempotency_key text not null unique,
  note text,
  created_at timestamptz not null default now()
);
create table if not exists public.redemptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id),
  amount_tzs bigint check (amount_tzs is null or amount_tzs > 0),
  reward_description text,
  payout_method text,
  payout_reference text,
  status text not null default 'pending' check (status in ('pending','approved','paid','rejected','cancelled')),
  created_at timestamptz not null default now()
);
create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id),
  title text not null,
  body text not null,
  read_at timestamptz,
  created_at timestamptz not null default now()
);
create table if not exists public.admin_audit_logs (
  id uuid primary key default gen_random_uuid(),
  actor_id uuid references public.profiles(id),
  action text not null,
  entity_type text not null,
  entity_id uuid,
  metadata jsonb not null default '{}',
  created_at timestamptz not null default now()
);

create index if not exists quests_feed_idx on public.quests(status, city, starts_at, ends_at);
create index if not exists claims_user_idx on public.quest_claims(user_id, reserved_at desc);
create index if not exists listings_business_idx on public.listings(business_id,status);

-- Transaction-safe claim: row lock prevents overselling the last slot.
create or replace function public.claim_quest(p_quest_id uuid)
returns public.quest_claims
language plpgsql security definer set search_path = public
as $$
declare
  v_user uuid := auth.uid();
  v_quest public.quests;
  v_claim public.quest_claims;
begin
  if v_user is null then raise exception 'Authentication required'; end if;
  select * into v_quest from public.quests where id = p_quest_id for update;
  if not found then raise exception 'Quest not found'; end if;
  if v_quest.status <> 'live' then raise exception 'Quest is not live'; end if;
  if now() < v_quest.starts_at or now() >= v_quest.ends_at then raise exception 'Quest is outside its active period'; end if;
  if v_quest.claimed_slots >= v_quest.total_slots then raise exception 'No slots remaining'; end if;
  if exists (select 1 from public.quest_claims where quest_id=p_quest_id and user_id=v_user and status in ('reserved','checked_in','verified','rewarded')) then
    raise exception 'You already have an active claim';
  end if;
  insert into public.quest_claims(quest_id,user_id) values(p_quest_id,v_user) returning * into v_claim;
  update public.quests set claimed_slots=claimed_slots+1 where id=p_quest_id;
  return v_claim;
end; $$;
revoke all on function public.claim_quest(uuid) from public;
grant execute on function public.claim_quest(uuid) to authenticated;

alter table public.profiles enable row level security;
alter table public.businesses enable row level security;
alter table public.listings enable row level security;
alter table public.quests enable row level security;
alter table public.quest_claims enable row level security;
alter table public.reward_wallets enable row level security;
alter table public.reward_transactions enable row level security;
alter table public.redemptions enable row level security;
alter table public.notifications enable row level security;
alter table public.admin_audit_logs enable row level security;

drop policy if exists "profile self select" on public.profiles;
create policy "profile self select" on public.profiles for select to authenticated using(id=auth.uid());
drop policy if exists "profile self update" on public.profiles;
create policy "profile self update" on public.profiles for update to authenticated using(id=auth.uid()) with check(id=auth.uid());
drop policy if exists "live quest feed" on public.quests;
create policy "live quest feed" on public.quests for select to anon,authenticated using(status='live' and now()>=starts_at and now()<ends_at);
drop policy if exists "published listings feed" on public.listings;
create policy "published listings feed" on public.listings for select to anon,authenticated using(status='published');
drop policy if exists "verified businesses public" on public.businesses;
create policy "verified businesses public" on public.businesses for select to anon,authenticated using(verified_at is not null);
drop policy if exists "claims self select" on public.quest_claims;
create policy "claims self select" on public.quest_claims for select to authenticated using(user_id=auth.uid());
drop policy if exists "wallet self select" on public.reward_wallets;
create policy "wallet self select" on public.reward_wallets for select to authenticated using(user_id=auth.uid());
drop policy if exists "transactions self select" on public.reward_transactions;
create policy "transactions self select" on public.reward_transactions for select to authenticated using(user_id=auth.uid());
drop policy if exists "redemptions self select" on public.redemptions;
create policy "redemptions self select" on public.redemptions for select to authenticated using(user_id=auth.uid());
drop policy if exists "notifications self select" on public.notifications;
create policy "notifications self select" on public.notifications for select to authenticated using(user_id=auth.uid());
