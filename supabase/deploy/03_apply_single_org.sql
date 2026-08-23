-- ============================================================================
-- Multi-tenancy follow-up: one user, one organization.
--
-- Run this AFTER 01_apply_all.sql, which is already applied. Do not re-run
-- that one -- this file carries only the new migration.
--
-- Wrapped in a transaction: the unique index and the two RPC guards enforce the
-- same rule, and half of that rule is worse than none.
--
--   https://supabase.com/dashboard/project/rfzcqgrjtjsckbzgaowi/sql/new
--
-- Expect: "Success. No rows returned". Verify with 04_verify_single_org.sql.
-- Idempotent: safe to re-run.
-- ============================================================================

begin;

-- ============================================================================
-- One user belongs to exactly one organization.
--
-- The earlier migrations allowed a user to be a member of several
-- organizations, on the assumption that one person might run more than one
-- business. That is not the model: each organization has its own owner and its
-- own staff, and no organization knows the others exist. The app therefore has
-- no organization switcher.
--
-- Without the constraint below, the UI and the data model disagree. A user
-- invited to a second organization would gain a membership the app gives them
-- no way to reach -- and, worse, whichever membership my_organizations()
-- happened to return first would silently decide which business they see.
-- Better to refuse the second membership outright, with an error someone can
-- act on.
--
-- Reversible: drop the unique index and the two guards to allow multi-org
-- membership again.
--
-- Idempotent: safe to re-run.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. At most one membership per user.
--
-- Built as a unique index rather than a table constraint so it can be created
-- with a clear name and dropped independently. If this fails, someone already
-- holds two memberships -- see the query at the bottom of this file.
-- ---------------------------------------------------------------------------
do $$
declare
  offenders int;
begin
  select count(*) into offenders
  from (
    select user_id from public.org_members group by user_id having count(*) > 1
  ) d;

  if offenders > 0 then
    raise exception
      '% user(s) belong to more than one organization; cannot enforce one-org-per-user. '
      'Resolve them first (see the diagnostic query at the end of this migration).',
      offenders;
  end if;
end
$$;

create unique index if not exists org_members_one_org_per_user_idx
  on public.org_members (user_id);

comment on index public.org_members_one_org_per_user_idx is
  'One organization per user. The app has no org switcher, so a second '
  'membership would be unreachable and would make which business a user sees '
  'depend on row order.';

-- ---------------------------------------------------------------------------
-- 2. create_organization: refuse if the caller already has one.
--
-- Replaces the previous version, which allowed up to ten organizations per
-- owner. The unique index alone would raise a bare constraint violation; this
-- gives a message the UI can show.
-- ---------------------------------------------------------------------------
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
  existing text;
begin
  if uid is null then
    raise exception 'not authenticated';
  end if;

  if coalesce(trim(_name), '') = '' then
    raise exception 'organization name is required';
  end if;

  select o.name into existing
  from public.org_members m
  join public.organizations o on o.id = m.org_id
  where m.user_id = uid
  limit 1;

  if existing is not null then
    raise exception 'This account already belongs to %.', existing
      using hint = 'Each account belongs to one business. Use a different email address to set up another.';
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

-- ---------------------------------------------------------------------------
-- 3. accept_invite: same rule, and it must not silently move someone.
--
-- The previous version did `on conflict (org_id, user_id) do update set role`,
-- which was fine when a user could hold several memberships. Now a user with
-- an existing membership elsewhere has to be turned away explicitly -- moving
-- them would detach them from a business whose data they may be the only
-- remaining admin for.
-- ---------------------------------------------------------------------------
create or replace function public.accept_invite(_token text)
returns public.organizations
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  uid      uuid := auth.uid();
  mail     text := lower(coalesce(auth.jwt() ->> 'email', ''));
  inv      public.org_invites;
  org      public.organizations;
  _outlet  uuid;
  existing text;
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

  select o.name into existing
  from public.org_members m
  join public.organizations o on o.id = m.org_id
  where m.user_id = uid
  limit 1;

  -- Already in the inviting organization: accepting again just updates the
  -- role, which is harmless and lets an invite double as a role change.
  if existing is not null then
    if exists (select 1 from public.org_members
                where user_id = uid and org_id = inv.org_id) then
      update public.org_members set role = inv.role
       where user_id = uid and org_id = inv.org_id;
    else
      raise exception 'This account already belongs to %.', existing
        using hint = 'Each account belongs to one business. Ask for an invite to a different email address.';
    end if;
  else
    insert into public.org_members (org_id, user_id, role)
    values (inv.org_id, uid, inv.role);
  end if;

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
-- 4. my_organization() -- the single-org accessor the app now uses.
--
-- my_organizations() is kept for compatibility, but the app wants one row and
-- should not have to decide which of several to trust.
-- ---------------------------------------------------------------------------
create or replace function public.my_organization()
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
  limit 1
$$;

revoke all on function public.my_organization() from public;
grant execute on function public.my_organization() to authenticated;

-- ---------------------------------------------------------------------------
-- Diagnostic, if step 1 raised: who holds more than one membership, and where.
--
--   select p.email, o.name as organization, m.role
--   from public.org_members m
--   join public.organizations o on o.id = m.org_id
--   left join public.profiles p on p.id = m.user_id
--   where m.user_id in (
--     select user_id from public.org_members group by user_id having count(*) > 1
--   )
--   order by p.email, o.name;
-- ---------------------------------------------------------------------------

commit;
