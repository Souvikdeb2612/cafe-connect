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
