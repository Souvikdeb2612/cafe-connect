-- ============================================================================
-- Multi-tenancy: core tables and helper functions
--
-- Introduces an "organization" (one restaurant business) as the tenant root.
-- Existing rows all belong to a single legacy organization, created and
-- backfilled in the next migration.
--
-- Idempotent: safe to re-run.
-- ============================================================================

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------------
-- organizations
-- ---------------------------------------------------------------------------
create table if not exists public.organizations (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  slug        text not null unique,
  currency    text not null default 'INR',
  created_by  uuid references auth.users(id) on delete set null,
  created_at  timestamptz not null default now()
);

comment on table public.organizations is
  'Tenant root. One row per restaurant business. Every business table carries org_id.';

-- ---------------------------------------------------------------------------
-- org_members: per-organization role assignment
--
-- Replaces the global public.user_roles table. Roles MUST be per-org: with a
-- global roles table, an admin of one business is an admin of every business.
-- ---------------------------------------------------------------------------
create table if not exists public.org_members (
  org_id      uuid not null references public.organizations(id) on delete cascade,
  user_id     uuid not null references auth.users(id) on delete cascade,
  role        text not null check (role in ('owner', 'admin', 'outlet_manager', 'staff')),
  created_at  timestamptz not null default now(),
  primary key (org_id, user_id)
);

create index if not exists org_members_user_id_idx on public.org_members (user_id);

comment on table public.org_members is
  'Membership + role of a user within one organization. Source of truth for authorization.';

-- ---------------------------------------------------------------------------
-- org_invites: how a second user joins an existing business
-- ---------------------------------------------------------------------------
create table if not exists public.org_invites (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references public.organizations(id) on delete cascade,
  email       text not null,
  role        text not null check (role in ('admin', 'outlet_manager', 'staff')),
  token       text not null unique default encode(gen_random_bytes(24), 'hex'),
  outlet_ids  uuid[] not null default '{}',
  invited_by  uuid references auth.users(id) on delete set null,
  accepted_at timestamptz,
  accepted_by uuid references auth.users(id) on delete set null,
  expires_at  timestamptz not null default now() + interval '14 days',
  created_at  timestamptz not null default now()
);

create index if not exists org_invites_org_id_idx on public.org_invites (org_id);
create index if not exists org_invites_email_idx on public.org_invites (lower(email));

-- ============================================================================
-- Helper functions
--
-- All are SECURITY DEFINER so they bypass RLS on org_members. This is not a
-- convenience: a policy on org_members that itself reads org_members causes
-- infinite recursion. Routing every membership lookup through a definer
-- function is what makes the policy set below terminate.
--
-- STABLE lets the planner call them once per statement rather than per row.
-- search_path is pinned to defeat search_path hijacking on a definer function.
-- ============================================================================

create or replace function public.user_org_ids()
returns setof uuid
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select org_id from public.org_members where user_id = auth.uid()
$$;

comment on function public.user_org_ids is
  'Org ids the current user belongs to. Bypasses RLS by design to avoid policy recursion.';

create or replace function public.is_org_member(_org uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.org_members
    where org_id = _org and user_id = auth.uid()
  )
$$;

create or replace function public.has_org_role(_org uuid, _roles text[])
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.org_members
    where org_id = _org
      and user_id = auth.uid()
      and role = any(_roles)
  )
$$;

comment on function public.has_org_role is
  'True when the current user holds any of _roles within _org.';

-- Convenience wrappers used throughout the policy set.
create or replace function public.is_org_admin(_org uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select public.has_org_role(_org, array['owner', 'admin'])
$$;

create or replace function public.can_write_org(_org uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select public.has_org_role(_org, array['owner', 'admin', 'outlet_manager'])
$$;

-- ---------------------------------------------------------------------------
-- Default org for the current user, used to auto-stamp org_id on insert.
-- Single-org users (the overwhelming majority) never need to send org_id.
-- ---------------------------------------------------------------------------
create or replace function public.current_org_id()
returns uuid
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select org_id
  from public.org_members
  where user_id = auth.uid()
  order by created_at
  limit 1
$$;

-- ---------------------------------------------------------------------------
-- Slug generation: url-safe, unique, derived from the business name.
-- ---------------------------------------------------------------------------
create or replace function public.generate_org_slug(_name text)
returns text
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  base      text;
  candidate text;
  n         int := 0;
begin
  base := regexp_replace(lower(coalesce(_name, '')), '[^a-z0-9]+', '-', 'g');
  base := trim(both '-' from base);
  if base = '' then
    base := 'org';
  end if;
  base := left(base, 40);

  candidate := base;
  while exists (select 1 from public.organizations where slug = candidate) loop
    n := n + 1;
    candidate := base || '-' || n::text;
  end loop;

  return candidate;
end
$$;
