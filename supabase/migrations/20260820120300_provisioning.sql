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
