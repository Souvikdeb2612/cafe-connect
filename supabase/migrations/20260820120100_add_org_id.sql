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
