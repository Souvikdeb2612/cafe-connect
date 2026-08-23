-- ============================================================================
-- Multi-tenancy: apply all five migrations as ONE transaction.
--
-- Generated from supabase/migrations/20260820*.sql -- do not edit here, edit
-- those and regenerate.
--
-- Why one transaction: DDL is transactional in Postgres, so either the whole
-- tenant boundary lands or none of it does. Applying the five files separately
-- leaves windows where org_id exists but the policies protecting it do not --
-- and in that window every tenant can read every other tenant.
--
-- Run this in the SQL editor of the project the app points at:
--   https://supabase.com/dashboard/project/rfzcqgrjtjsckbzgaowi/sql/new
--
-- BEFORE RUNNING:
--   1. Take a backup (Database -> Backups).
--   2. Run 00_preflight_snapshot.sql and keep the output -- this migration
--      drops every existing policy on the affected tables, and their
--      definitions are not recorded anywhere else.
--
-- AFTER RUNNING: 02_verify.sql, then set CAFE_ORG_ID on the bot and restart it.
--
-- Idempotent: safe to re-run.
-- ============================================================================

begin;


-- ==========================================================================
-- BEGIN 20260820120000_multi_tenancy_core.sql
-- ==========================================================================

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

-- END 20260820120000_multi_tenancy_core.sql

-- ==========================================================================
-- BEGIN 20260820120100_add_org_id.sql
-- ==========================================================================

-- ============================================================================
-- Multi-tenancy: add org_id to every business table, backfill, enforce.
--
-- All pre-existing rows belong to one "legacy" organization. Existing
-- public.user_roles rows are migrated into public.org_members scoped to it.
--
-- Fails loudly if any row cannot be attributed to an organization. A silently
-- nullable org_id would leave rows invisible to every policy below, which reads
-- as data loss.
--
-- Idempotent: safe to re-run.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Add the column everywhere (only to tables that actually exist).
-- ---------------------------------------------------------------------------
do $$
declare
  t text;
  tables text[] := array[
    'outlets', 'categories', 'menu_items', 'sales', 'sale_items',
    'expenses', 'grocery_purchases', 'capital_additions', 'user_outlets'
  ];
begin
  foreach t in array tables loop
    if exists (
      select 1 from information_schema.tables
      where table_schema = 'public' and table_name = t
    ) then
      execute format('alter table public.%I add column if not exists org_id uuid', t);
    else
      raise notice 'skipping %: table does not exist', t;
    end if;
  end loop;
end
$$;

-- ---------------------------------------------------------------------------
-- 2. Create the legacy organization and backfill.
-- ---------------------------------------------------------------------------
do $$
declare
  legacy_org  uuid;
  owner_uid   uuid;
  has_data    boolean;
begin
  -- Only provision a legacy org if there is pre-existing data to attribute.
  select exists (select 1 from public.outlets)
      or exists (select 1 from public.menu_items)
      or exists (select 1 from public.sales)
    into has_data;

  select id into legacy_org from public.organizations where slug = 'legacy-cafe';

  if legacy_org is null and has_data then
    -- Prefer an existing admin as owner; fall back to the earliest sale author.
    select ur.user_id into owner_uid
    from public.user_roles ur
    where ur.role::text = 'admin'
    limit 1;

    if owner_uid is null then
      select created_by into owner_uid
      from public.sales
      where created_by is not null
      order by created_at
      limit 1;
    end if;

    insert into public.organizations (name, slug, created_by)
    values ('Cafe Manager', 'legacy-cafe', owner_uid)
    returning id into legacy_org;

    raise notice 'created legacy organization %', legacy_org;
  end if;

  if legacy_org is null then
    raise notice 'no pre-existing data; skipping backfill';
    return;
  end if;

  -- Tables that hang directly off the organization.
  update public.outlets            set org_id = legacy_org where org_id is null;
  update public.categories         set org_id = legacy_org where org_id is null;
  update public.menu_items         set org_id = legacy_org where org_id is null;
  update public.capital_additions  set org_id = legacy_org where org_id is null;

  -- Tables that reach the organization through an outlet.
  update public.sales s
     set org_id = o.org_id
    from public.outlets o
   where s.outlet_id = o.id and s.org_id is null;

  update public.expenses e
     set org_id = o.org_id
    from public.outlets o
   where e.outlet_id = o.id and e.org_id is null;

  update public.grocery_purchases g
     set org_id = o.org_id
    from public.outlets o
   where g.outlet_id = o.id and g.org_id is null;

  update public.user_outlets uo
     set org_id = o.org_id
    from public.outlets o
   where uo.outlet_id = o.id and uo.org_id is null;

  -- sale_items reaches it through its parent sale.
  update public.sale_items si
     set org_id = s.org_id
    from public.sales s
   where si.sale_id = s.id and si.org_id is null;

  -- Anything still unattributed (orphaned outlet_id) falls to the legacy org
  -- rather than being stranded outside every policy.
  update public.sales             set org_id = legacy_org where org_id is null;
  update public.expenses          set org_id = legacy_org where org_id is null;
  update public.grocery_purchases set org_id = legacy_org where org_id is null;
  update public.sale_items        set org_id = legacy_org where org_id is null;
  update public.user_outlets      set org_id = legacy_org where org_id is null;

  -- ------------------------------------------------------------------
  -- Migrate global user_roles -> per-org org_members.
  -- ------------------------------------------------------------------
  insert into public.org_members (org_id, user_id, role)
  select legacy_org, ur.user_id,
         case ur.role::text
           when 'admin'          then 'admin'
           when 'outlet_manager' then 'outlet_manager'
           else 'staff'
         end
  from public.user_roles ur
  on conflict (org_id, user_id) do nothing;

  -- Exactly one owner: the organization creator, or the first admin.
  if not exists (
    select 1 from public.org_members where org_id = legacy_org and role = 'owner'
  ) then
    update public.org_members
       set role = 'owner'
     where org_id = legacy_org
       and user_id = coalesce(
             (select created_by from public.organizations where id = legacy_org),
             (select user_id from public.org_members
               where org_id = legacy_org and role = 'admin'
               order by created_at limit 1)
           );
  end if;
end
$$;

-- ---------------------------------------------------------------------------
-- 3. Enforce: foreign key, NOT NULL, and an index on every tenant column.
--
-- The index is not optional. The RLS predicate below filters on org_id for
-- every single query the app makes; without it each read degrades to a seq
-- scan over all tenants' rows.
-- ---------------------------------------------------------------------------
do $$
declare
  t          text;
  orphans    bigint;
  tables text[] := array[
    'outlets', 'categories', 'menu_items', 'sales', 'sale_items',
    'expenses', 'grocery_purchases', 'capital_additions', 'user_outlets'
  ];
begin
  foreach t in array tables loop
    if not exists (
      select 1 from information_schema.tables
      where table_schema = 'public' and table_name = t
    ) then
      continue;
    end if;

    execute format('select count(*) from public.%I where org_id is null', t) into orphans;
    if orphans > 0 then
      raise exception
        'cannot enforce org_id on public.%: % row(s) still have a null org_id. '
        'Attribute them to an organization, then re-run this migration.', t, orphans;
    end if;

    -- Foreign key (named so the guard below is reliable).
    if not exists (
      select 1 from pg_constraint
      where conname = t || '_org_id_fkey' and conrelid = format('public.%I', t)::regclass
    ) then
      execute format(
        'alter table public.%I add constraint %I foreign key (org_id) '
        'references public.organizations(id) on delete cascade',
        t, t || '_org_id_fkey'
      );
    end if;

    execute format('alter table public.%I alter column org_id set not null', t);
    execute format('create index if not exists %I on public.%I (org_id)', t || '_org_id_idx', t);
  end loop;
end
$$;

-- Composite indexes matching the app's actual access patterns
-- (org scope + date range, org scope + outlet).
create index if not exists sales_org_date_idx
  on public.sales (org_id, date desc);
create index if not exists sales_org_outlet_date_idx
  on public.sales (org_id, outlet_id, date desc);
create index if not exists expenses_org_date_idx
  on public.expenses (org_id, date desc);
create index if not exists expenses_org_outlet_date_idx
  on public.expenses (org_id, outlet_id, date desc);
create index if not exists grocery_purchases_org_date_idx
  on public.grocery_purchases (org_id, date desc);
create index if not exists capital_additions_org_date_idx
  on public.capital_additions (org_id, date desc);
create index if not exists sale_items_sale_id_idx
  on public.sale_items (sale_id);

comment on table public.user_roles is
  'DEPRECATED: superseded by public.org_members (roles must be per-organization). '
  'Retained for rollback only; no policy or application code reads it.';

-- END 20260820120100_add_org_id.sql

-- ==========================================================================
-- BEGIN 20260820120200_rls_policies.sql
-- ==========================================================================

-- ============================================================================
-- Multi-tenancy: row level security.
--
-- This migration is the actual tenant boundary. Client-side .eq("org_id", ...)
-- filtering is presentation only -- the publishable key ships inside the JS
-- bundle, so any browser can issue arbitrary PostgREST queries. Everything that
-- keeps one business from reading another's books lives in this file.
--
-- Two things it also fixes, both pre-existing:
--   1. The `anon` role could SELECT from outlets, menu_items, sales, sale_items
--      and expenses with no login at all. Grants are revoked below.
--   2. capital_additions carried `for select ... using (true)`, readable by
--      every authenticated user. Policies are dropped and replaced.
--
-- DESTRUCTIVE: drops every existing policy on the tables listed in
-- `tenant_tables` before recreating them. Old policies are OR'd with new ones,
-- so leaving a permissive policy in place would defeat the whole migration.
-- Capture `select * from pg_policies where schemaname = 'public'` first if you
-- want a record of what was there.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 0. Outlet-level access helper.
--
-- user_outlets already existed and the Users screen already assigns outlets,
-- but nothing enforced it. It is enforced from here on.
--
-- Fallback: a member with zero assignments in an org sees every outlet in that
-- org. Without this, every currently-unassigned staff account would open to an
-- empty app the moment this deploys. Assign outlets to tighten.
-- ---------------------------------------------------------------------------
create or replace function public.can_access_outlet(_org uuid, _outlet uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select
    public.is_org_admin(_org)
    or exists (
      select 1 from public.user_outlets
      where user_id = auth.uid() and outlet_id = _outlet
    )
    or not exists (
      select 1 from public.user_outlets
      where user_id = auth.uid() and org_id = _org
    )
$$;

create or replace function public.shares_org_with(_user uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1
    from public.org_members mine
    join public.org_members theirs on theirs.org_id = mine.org_id
    where mine.user_id = auth.uid() and theirs.user_id = _user
  )
$$;

-- ---------------------------------------------------------------------------
-- 1. Enable RLS, drop every stale policy, and revoke the anon role.
-- ---------------------------------------------------------------------------
do $$
declare
  t   text;
  pol record;
  tenant_tables text[] := array[
    'organizations', 'org_members', 'org_invites', 'profiles',
    'outlets', 'categories', 'menu_items', 'sales', 'sale_items',
    'expenses', 'grocery_purchases', 'capital_additions', 'user_outlets',
    'user_roles'
  ];
begin
  foreach t in array tenant_tables loop
    if not exists (
      select 1 from information_schema.tables
      where table_schema = 'public' and table_name = t
    ) then
      continue;
    end if;

    execute format('alter table public.%I enable row level security', t);

    for pol in
      select policyname from pg_policies
      where schemaname = 'public' and tablename = t
    loop
      execute format('drop policy if exists %I on public.%I', pol.policyname, t);
      raise notice 'dropped policy %.%', t, pol.policyname;
    end loop;

    -- Close the unauthenticated read hole. The app requires a session for
    -- every screen, so anon needs no access to any of these.
    execute format('revoke all on table public.%I from anon', t);
    execute format('grant select, insert, update, delete on table public.%I to authenticated', t);
    -- The Telegram bot connects as service_role. Granting it explicitly means
    -- this migration does not depend on the project's default privileges
    -- happening to cover the tables created above.
    execute format('grant select, insert, update, delete on table public.%I to service_role', t);
  end loop;
end
$$;

-- ============================================================================
-- 2. Policies
--
-- Note on UPDATE: every update policy needs BOTH `using` (which rows may be
-- targeted) and `with check` (what they may become). With only `using`, a
-- member can UPDATE a row's org_id and hand their own data to another tenant.
-- ============================================================================

-- --------------------------------- organizations ---------------------------
create policy "org_select_member" on public.organizations
  for select to authenticated
  using (public.is_org_member(id));

create policy "org_update_admin" on public.organizations
  for update to authenticated
  using (public.is_org_admin(id))
  with check (public.is_org_member(id));

create policy "org_delete_owner" on public.organizations
  for delete to authenticated
  using (public.has_org_role(id, array['owner']));

-- No INSERT policy. Organizations are created only through
-- public.create_organization(), which is SECURITY DEFINER and also writes the
-- owner's org_members row in the same transaction. A direct client insert
-- would leave an organization with no members -- unreachable and undeletable.

-- --------------------------------- org_members -----------------------------
-- These read org_members while protecting org_members. They terminate only
-- because is_org_member / is_org_admin are SECURITY DEFINER and bypass RLS.
create policy "members_select_same_org" on public.org_members
  for select to authenticated
  using (public.is_org_member(org_id));

create policy "members_insert_admin" on public.org_members
  for insert to authenticated
  with check (public.is_org_admin(org_id));

create policy "members_update_admin" on public.org_members
  for update to authenticated
  using (public.is_org_admin(org_id))
  with check (public.is_org_admin(org_id));

create policy "members_delete_admin" on public.org_members
  for delete to authenticated
  using (public.is_org_admin(org_id));

-- --------------------------------- org_invites -----------------------------
create policy "invites_select" on public.org_invites
  for select to authenticated
  using (
    public.is_org_admin(org_id)
    or lower(email) = lower(coalesce(auth.jwt() ->> 'email', ''))
  );

create policy "invites_insert_admin" on public.org_invites
  for insert to authenticated
  with check (public.is_org_admin(org_id) and role <> 'owner');

create policy "invites_update_admin" on public.org_invites
  for update to authenticated
  using (public.is_org_admin(org_id))
  with check (public.is_org_admin(org_id));

create policy "invites_delete_admin" on public.org_invites
  for delete to authenticated
  using (public.is_org_admin(org_id));

-- --------------------------------- profiles --------------------------------
create policy "profiles_select_self_or_coworker" on public.profiles
  for select to authenticated
  using (id = auth.uid() or public.shares_org_with(id));

create policy "profiles_update_self" on public.profiles
  for update to authenticated
  using (id = auth.uid())
  with check (id = auth.uid());

create policy "profiles_insert_self" on public.profiles
  for insert to authenticated
  with check (id = auth.uid());

-- --------------------------------- outlets ---------------------------------
create policy "outlets_select_member" on public.outlets
  for select to authenticated
  using (org_id in (select public.user_org_ids()));

create policy "outlets_insert_admin" on public.outlets
  for insert to authenticated
  with check (public.is_org_admin(org_id));

create policy "outlets_update_admin" on public.outlets
  for update to authenticated
  using (public.is_org_admin(org_id))
  with check (public.is_org_admin(org_id));

create policy "outlets_delete_admin" on public.outlets
  for delete to authenticated
  using (public.is_org_admin(org_id));

-- --------------------------------- user_outlets ----------------------------
create policy "user_outlets_select" on public.user_outlets
  for select to authenticated
  using (org_id in (select public.user_org_ids()));

create policy "user_outlets_insert_admin" on public.user_outlets
  for insert to authenticated
  with check (public.is_org_admin(org_id));

create policy "user_outlets_update_admin" on public.user_outlets
  for update to authenticated
  using (public.is_org_admin(org_id))
  with check (public.is_org_admin(org_id));

create policy "user_outlets_delete_admin" on public.user_outlets
  for delete to authenticated
  using (public.is_org_admin(org_id));

-- --------------------------------- categories ------------------------------
create policy "categories_select_member" on public.categories
  for select to authenticated
  using (org_id in (select public.user_org_ids()));

create policy "categories_insert_admin" on public.categories
  for insert to authenticated
  with check (public.is_org_admin(org_id));

create policy "categories_update_admin" on public.categories
  for update to authenticated
  using (public.is_org_admin(org_id))
  with check (public.is_org_admin(org_id));

create policy "categories_delete_admin" on public.categories
  for delete to authenticated
  using (public.is_org_admin(org_id));

-- --------------------------------- menu_items ------------------------------
create policy "menu_items_select_member" on public.menu_items
  for select to authenticated
  using (org_id in (select public.user_org_ids()));

create policy "menu_items_insert_admin" on public.menu_items
  for insert to authenticated
  with check (public.is_org_admin(org_id));

create policy "menu_items_update_admin" on public.menu_items
  for update to authenticated
  using (public.is_org_admin(org_id))
  with check (public.is_org_admin(org_id));

create policy "menu_items_delete_admin" on public.menu_items
  for delete to authenticated
  using (public.is_org_admin(org_id));

-- --------------------------------- sales -----------------------------------
-- Staff may record sales (they work the till) but may not amend or delete them.
create policy "sales_select" on public.sales
  for select to authenticated
  using (
    org_id in (select public.user_org_ids())
    and public.can_access_outlet(org_id, outlet_id)
  );

create policy "sales_insert" on public.sales
  for insert to authenticated
  with check (
    public.is_org_member(org_id)
    and public.can_access_outlet(org_id, outlet_id)
  );

create policy "sales_update" on public.sales
  for update to authenticated
  using (public.can_write_org(org_id) and public.can_access_outlet(org_id, outlet_id))
  with check (public.can_write_org(org_id) and public.can_access_outlet(org_id, outlet_id));

create policy "sales_delete" on public.sales
  for delete to authenticated
  using (public.is_org_admin(org_id));

-- --------------------------------- sale_items ------------------------------
-- The parent-sale check stops a line item being attached to another tenant's
-- sale even when its own org_id is stamped correctly.
create policy "sale_items_select" on public.sale_items
  for select to authenticated
  using (org_id in (select public.user_org_ids()));

create policy "sale_items_insert" on public.sale_items
  for insert to authenticated
  with check (
    public.is_org_member(org_id)
    and exists (
      select 1 from public.sales s
      where s.id = sale_id and s.org_id = sale_items.org_id
    )
  );

create policy "sale_items_update" on public.sale_items
  for update to authenticated
  using (public.can_write_org(org_id))
  with check (public.can_write_org(org_id));

create policy "sale_items_delete" on public.sale_items
  for delete to authenticated
  using (public.can_write_org(org_id));

-- --------------------------------- expenses --------------------------------
create policy "expenses_select" on public.expenses
  for select to authenticated
  using (
    org_id in (select public.user_org_ids())
    and public.can_access_outlet(org_id, outlet_id)
  );

create policy "expenses_insert" on public.expenses
  for insert to authenticated
  with check (
    public.can_write_org(org_id)
    and public.can_access_outlet(org_id, outlet_id)
  );

create policy "expenses_update" on public.expenses
  for update to authenticated
  using (public.can_write_org(org_id) and public.can_access_outlet(org_id, outlet_id))
  with check (public.can_write_org(org_id) and public.can_access_outlet(org_id, outlet_id));

create policy "expenses_delete" on public.expenses
  for delete to authenticated
  using (public.can_write_org(org_id));

-- --------------------------------- grocery_purchases -----------------------
create policy "groceries_select" on public.grocery_purchases
  for select to authenticated
  using (
    org_id in (select public.user_org_ids())
    and public.can_access_outlet(org_id, outlet_id)
  );

create policy "groceries_insert" on public.grocery_purchases
  for insert to authenticated
  with check (
    public.can_write_org(org_id)
    and public.can_access_outlet(org_id, outlet_id)
  );

create policy "groceries_update" on public.grocery_purchases
  for update to authenticated
  using (public.can_write_org(org_id) and public.can_access_outlet(org_id, outlet_id))
  with check (public.can_write_org(org_id) and public.can_access_outlet(org_id, outlet_id));

create policy "groceries_delete" on public.grocery_purchases
  for delete to authenticated
  using (public.can_write_org(org_id));

-- --------------------------------- capital_additions -----------------------
-- Readable org-wide because the Dashboard's "Total Funds" figure is
-- sales - expenses + capital; hiding the capital leg from staff would show them
-- a wrong number rather than no number. Writes stay admin-only.
create policy "capital_select_member" on public.capital_additions
  for select to authenticated
  using (org_id in (select public.user_org_ids()));

create policy "capital_insert_admin" on public.capital_additions
  for insert to authenticated
  with check (public.is_org_admin(org_id));

create policy "capital_update_admin" on public.capital_additions
  for update to authenticated
  using (public.is_org_admin(org_id))
  with check (public.is_org_admin(org_id));

create policy "capital_delete_admin" on public.capital_additions
  for delete to authenticated
  using (public.is_org_admin(org_id));

-- --------------------------------- user_roles (deprecated) -----------------
-- Left readable for self only, so a rollback can inspect it. Nothing reads it.
do $$
begin
  if exists (
    select 1 from information_schema.tables
    where table_schema = 'public' and table_name = 'user_roles'
  ) then
    execute 'create policy "user_roles_select_self" on public.user_roles
               for select to authenticated using (user_id = auth.uid())';
  end if;
end
$$;

-- END 20260820120200_rls_policies.sql

-- ==========================================================================
-- BEGIN 20260820120300_provisioning.sql
-- ==========================================================================

-- ============================================================================
-- Multi-tenancy: provisioning, auto-stamping, and integrity guards.
--
--   * org_id is stamped server-side on insert -- the client never has to be
--     trusted to send it, and cannot send a foreign one (the RLS with-check
--     still validates whatever arrives).
--   * org_id is immutable after insert.
--   * An organization can never lose its last owner.
--   * Signup -> organization creation and invite acceptance are single
--     transactions, so a half-provisioned tenant is not reachable.
--
-- Idempotent: safe to re-run.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Auto-stamp org_id on insert.
-- ---------------------------------------------------------------------------
create or replace function public.set_org_id()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.org_id is null then
    new.org_id := public.current_org_id();
    if new.org_id is null then
      raise exception 'no organization for user % -- cannot insert into %',
        auth.uid(), tg_table_name
        using hint = 'The user must belong to an organization first.';
    end if;
  end if;
  return new;
end
$$;

-- ---------------------------------------------------------------------------
-- 2. Make org_id immutable.
--
-- The UPDATE policies already carry a with-check, but that only proves the new
-- org is one the user belongs to. A user in two organizations could still move
-- rows between them and corrupt both sets of books.
-- ---------------------------------------------------------------------------
create or replace function public.guard_org_id_immutable()
returns trigger
language plpgsql
as $$
begin
  if new.org_id is distinct from old.org_id then
    raise exception 'org_id is immutable (table %, row %)', tg_table_name, old.org_id
      using hint = 'Delete and recreate the row in the target organization instead.';
  end if;
  return new;
end
$$;

do $$
declare
  t text;
  tables text[] := array[
    'outlets', 'categories', 'menu_items', 'sales', 'sale_items',
    'expenses', 'grocery_purchases', 'capital_additions', 'user_outlets'
  ];
begin
  foreach t in array tables loop
    if not exists (
      select 1 from information_schema.tables
      where table_schema = 'public' and table_name = t
    ) then
      continue;
    end if;

    execute format('drop trigger if exists set_org_id_trg on public.%I', t);
    execute format(
      'create trigger set_org_id_trg before insert on public.%I '
      'for each row execute function public.set_org_id()', t
    );

    execute format('drop trigger if exists guard_org_id_trg on public.%I', t);
    execute format(
      'create trigger guard_org_id_trg before update on public.%I '
      'for each row execute function public.guard_org_id_immutable()', t
    );
  end loop;
end
$$;

-- ---------------------------------------------------------------------------
-- 3. An organization must always have at least one owner.
-- ---------------------------------------------------------------------------
create or replace function public.guard_last_owner()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  target_org uuid := coalesce(old.org_id, new.org_id);
  owners     int;
begin
  -- Only relevant when an owner is being removed or demoted.
  if tg_op = 'UPDATE' and not (old.role = 'owner' and new.role <> 'owner') then
    return new;
  end if;
  if tg_op = 'DELETE' and old.role <> 'owner' then
    return old;
  end if;

  select count(*) into owners
  from public.org_members
  where org_id = target_org and role = 'owner';

  if owners <= 1 then
    raise exception 'cannot remove the last owner of organization %', target_org
      using hint = 'Promote another member to owner first.';
  end if;

  if tg_op = 'DELETE' then return old; end if;
  return new;
end
$$;

drop trigger if exists guard_last_owner_trg on public.org_members;
create trigger guard_last_owner_trg
  before update or delete on public.org_members
  for each row execute function public.guard_last_owner();

-- ---------------------------------------------------------------------------
-- 4. Profile row for every auth user.
--
-- Created only if the project does not already have such a trigger, so an
-- existing Lovable/Supabase scaffold is left alone.
-- ---------------------------------------------------------------------------
create or replace function public.ensure_profile()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  insert into public.profiles (id, email, full_name)
  values (
    new.id,
    new.email,
    coalesce(new.raw_user_meta_data ->> 'full_name', '')
  )
  on conflict (id) do nothing;
  return new;
end
$$;

do $$
begin
  if not exists (
    select 1 from pg_trigger
    where tgrelid = 'auth.users'::regclass
      and not tgisinternal
  ) then
    create trigger ensure_profile_trg
      after insert on auth.users
      for each row execute function public.ensure_profile();
    raise notice 'installed ensure_profile trigger on auth.users';
  else
    raise notice 'auth.users already has a trigger; leaving profile creation alone';
  end if;
end
$$;

-- ============================================================================
-- 5. create_organization -- the signup path for a new restaurant business.
--
-- SECURITY DEFINER because it writes the organization and its first
-- org_members row together. Split across two client calls, a failed second
-- call would leave an organization nobody belongs to: invisible to every
-- policy, and impossible to delete or join.
-- ============================================================================
create or replace function public.create_organization(
  _name        text,
  _outlet_name text default null,
  _currency    text default 'INR'
)
returns public.organizations
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  uid     uuid := auth.uid();
  new_org public.organizations;
begin
  if uid is null then
    raise exception 'not authenticated';
  end if;

  if coalesce(trim(_name), '') = '' then
    raise exception 'organization name is required';
  end if;

  -- Cheap abuse brake: one user cannot spin up unlimited tenants.
  if (select count(*) from public.org_members
        where user_id = uid and role = 'owner') >= 10 then
    raise exception 'organization limit reached for this account';
  end if;

  insert into public.organizations (name, slug, currency, created_by)
  values (trim(_name), public.generate_org_slug(_name), coalesce(_currency, 'INR'), uid)
  returning * into new_org;

  insert into public.org_members (org_id, user_id, role)
  values (new_org.id, uid, 'owner');

  -- Seed the expense categories the Expenses screen expects to find.
  insert into public.categories (org_id, name, type)
  values
    (new_org.id, 'Groceries',  'expense'),
    (new_org.id, 'Salaries',   'expense'),
    (new_org.id, 'Rent',       'expense'),
    (new_org.id, 'Utilities',  'expense'),
    (new_org.id, 'Equipment',  'expense'),
    (new_org.id, 'Marketing',  'expense'),
    (new_org.id, 'Other',      'expense');

  -- A first outlet, so Sales and Expenses are usable immediately.
  insert into public.outlets (org_id, name, address, phone, is_active)
  values (new_org.id, coalesce(nullif(trim(_outlet_name), ''), trim(_name)), '', '', true);

  return new_org;
end
$$;

revoke all on function public.create_organization(text, text, text) from public;
grant execute on function public.create_organization(text, text, text) to authenticated;

-- ============================================================================
-- 6. Invites -- how a second user joins an existing business.
-- ============================================================================
create or replace function public.accept_invite(_token text)
returns public.organizations
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  uid    uuid := auth.uid();
  mail   text := lower(coalesce(auth.jwt() ->> 'email', ''));
  inv     public.org_invites;
  org     public.organizations;
  _outlet uuid;
begin
  if uid is null then
    raise exception 'not authenticated';
  end if;

  select * into inv
  from public.org_invites
  where token = _token
  for update;

  if not found then
    raise exception 'invite not found';
  end if;
  if inv.accepted_at is not null then
    raise exception 'invite already used';
  end if;
  if inv.expires_at < now() then
    raise exception 'invite has expired';
  end if;
  -- Binding the invite to its email stops a leaked token being redeemed by
  -- whoever happens to find it.
  if lower(inv.email) <> mail then
    raise exception 'this invite was issued to a different email address';
  end if;

  insert into public.org_members (org_id, user_id, role)
  values (inv.org_id, uid, inv.role)
  on conflict (org_id, user_id) do update set role = excluded.role;

  foreach _outlet in array inv.outlet_ids loop
    insert into public.user_outlets (org_id, user_id, outlet_id)
    values (inv.org_id, uid, _outlet)
    on conflict do nothing;
  end loop;

  update public.org_invites
     set accepted_at = now(), accepted_by = uid
   where id = inv.id;

  select * into org from public.organizations where id = inv.org_id;
  return org;
end
$$;

revoke all on function public.accept_invite(text) from public;
grant execute on function public.accept_invite(text) to authenticated;

-- ---------------------------------------------------------------------------
-- 7. Membership listing for the app shell.
--
-- The client needs "which organizations am I in, and as what" before it has an
-- organization selected, together with member counts the org_members policy
-- would otherwise let it compute only one org at a time.
-- ---------------------------------------------------------------------------
create or replace function public.my_organizations()
returns table (
  id           uuid,
  name         text,
  slug         text,
  currency     text,
  role         text,
  member_count bigint,
  created_at   timestamptz
)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select o.id, o.name, o.slug, o.currency, m.role,
         (select count(*) from public.org_members x where x.org_id = o.id),
         o.created_at
  from public.organizations o
  join public.org_members m on m.org_id = o.id and m.user_id = auth.uid()
  order by o.created_at
$$;

revoke all on function public.my_organizations() from public;
grant execute on function public.my_organizations() to authenticated;

-- END 20260820120300_provisioning.sql

-- ==========================================================================
-- BEGIN 20260820120400_derive_org_from_parent.sql
-- ==========================================================================

-- ============================================================================
-- Derive org_id from a row's parent instead of only from the caller.
--
-- The Telegram bot (cafe-connect-telegram-bot/) connects with the service role
-- key. That bypasses RLS, so no policy blocks it -- but it also means auth.uid()
-- is NULL, and the bot inserts sales/sale_items/expenses with an outlet_id and
-- no org_id. Under the original set_org_id() every one of those inserts would
-- fail with "no organization for user", taking the bot down.
--
-- A row that names an outlet, or a parent sale, already says which organization
-- it belongs to. Read it from there first and fall back to the caller's
-- membership only when there is nothing to derive from.
--
-- This does not widen what a browser client can do: the RLS with-check still
-- validates the derived org_id against the caller's memberships, so deriving a
-- foreign org from a foreign outlet fails the policy just as before.
--
-- Idempotent: safe to re-run.
-- ============================================================================

create or replace function public.set_org_id()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  rec     jsonb;
  derived uuid;
begin
  if new.org_id is not null then
    return new;
  end if;

  rec := to_jsonb(new);

  -- 1. The outlet the row belongs to.
  if rec ? 'outlet_id' and nullif(rec ->> 'outlet_id', '') is not null then
    select org_id into derived
    from public.outlets
    where id = (rec ->> 'outlet_id')::uuid;
  end if;

  -- 2. The parent sale, for sale_items.
  if derived is null and rec ? 'sale_id' and nullif(rec ->> 'sale_id', '') is not null then
    select org_id into derived
    from public.sales
    where id = (rec ->> 'sale_id')::uuid;
  end if;

  -- 3. The caller's own organization.
  if derived is null then
    derived := public.current_org_id();
  end if;

  if derived is null then
    raise exception
      'cannot determine organization for insert into % (auth.uid() = %)',
      tg_table_name, auth.uid()
      using hint = 'Supply org_id explicitly, or reference an outlet that belongs to one.';
  end if;

  new.org_id := derived;
  return new;
end
$$;

-- END 20260820120400_derive_org_from_parent.sql

commit;

-- Reminder: the bot's writes fail until CAFE_ORG_ID is set and it restarts.
-- Get the id with:  select id, name from public.organizations;
