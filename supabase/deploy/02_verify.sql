-- ============================================================================
-- Post-migration verification. Run after 01_apply_all.sql.
--
-- SECTION A is one query returning one result set, because the dashboard SQL
-- editor only displays the output of the LAST statement in a script -- run a
-- multi-statement file and you silently see only the final answer. Every check
-- states its expected value and computes its own PASS/FAIL.
--
-- SECTION B has the same checks broken out, for when something says FAIL and
-- you need the detail. Run those one at a time (select the query, then Run).
--
-- Project: https://supabase.com/dashboard/project/rfzcqgrjtjsckbzgaowi/sql/new
-- ============================================================================


-- ============================================================================
-- SECTION A -- run this. Checks 1-10 must all say PASS.
--
-- Checks 11-13 have no fixed expectation: compare them against the totals from
-- 00_preflight_snapshot.sql. The migration adds columns and swaps policies; it
-- must not move a single rupee.
-- ============================================================================
with checks as (
  select 1 as n, 'organizations' as check_name,
    (select count(*)::text from public.organizations) as actual, '1' as expected
  union all select 2, 'owners',
    (select count(*)::text from public.org_members where role = 'owner'), '1'
  union all select 3, 'rows with null org_id',
    ((select count(*) from public.outlets           where org_id is null)
    +(select count(*) from public.categories        where org_id is null)
    +(select count(*) from public.menu_items        where org_id is null)
    +(select count(*) from public.sales             where org_id is null)
    +(select count(*) from public.sale_items        where org_id is null)
    +(select count(*) from public.expenses          where org_id is null)
    +(select count(*) from public.grocery_purchases where org_id is null)
    +(select count(*) from public.capital_additions where org_id is null)
    +(select count(*) from public.user_outlets      where org_id is null))::text, '0'
  union all select 4, 'anon grants remaining',
    (select count(*)::text from information_schema.role_table_grants
      where grantee = 'anon' and table_schema = 'public'), '0'
  union all select 5, 'tables with RLS off',
    (select count(*)::text from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity
        and c.relname in ('organizations','org_members','org_invites','profiles','outlets',
          'categories','menu_items','sales','sale_items','expenses','grocery_purchases',
          'capital_additions','user_outlets')), '0'
  -- 51 = organizations 3 + profiles 3 + user_roles 1 + four each for
  -- org_members, org_invites, outlets, user_outlets, categories, menu_items,
  -- sales, sale_items, expenses, grocery_purchases, capital_additions.
  union all select 6, 'policies',
    (select count(*)::text from pg_policies where schemaname = 'public'), '51'
  -- 17 = nine *_org_id_idx, six composite (org_id, date) / (org_id, outlet_id,
  -- date), org_invites_org_id_idx, and org_members_pkey -- whose definition is
  -- (org_id, user_id) and so matches the filter.
  union all select 7, 'org_id indexes',
    (select count(*)::text from pg_indexes
      where schemaname = 'public' and indexdef like '%org_id%'), '17'
  union all select 8, 'helper functions',
    (select count(*)::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname in ('user_org_ids','is_org_member',
        'has_org_role','is_org_admin','can_write_org','current_org_id','can_access_outlet',
        'shares_org_with','set_org_id','guard_org_id_immutable','guard_last_owner',
        'create_organization','accept_invite','my_organizations','generate_org_slug')), '15'
  -- 18 = set_org_id_trg and guard_org_id_trg on each of the nine tables.
  union all select 9, 'org_id triggers',
    (select count(*)::text from pg_trigger t join pg_class c on c.oid = t.tgrelid
      where not t.tgisinternal
        and t.tgname in ('set_org_id_trg','guard_org_id_trg')), '18'
  union all select 10, 'last-owner guard',
    (select count(*)::text from pg_trigger
      where not tgisinternal and tgname = 'guard_last_owner_trg'), '1'
  union all select 11, 'total sales',
    (select coalesce(sum(total_revenue), 0)::text from public.sales), 'compare to preflight'
  union all select 12, 'total expenses',
    (select coalesce(sum(amount), 0)::text from public.expenses), 'compare to preflight'
  union all select 13, 'total capital',
    (select coalesce(sum(amount), 0)::text from public.capital_additions), 'compare to preflight'
)
select n, check_name, actual, expected,
       case when expected like 'compare%' then 'CHECK MANUALLY'
            when actual = expected then 'PASS'
            else 'FAIL' end as status
from checks
order by n;


-- ============================================================================
-- SECTION B -- detail. Only needed when Section A reports a FAIL.
-- Select one query at a time and Run, or the editor shows you only the last.
-- ============================================================================

-- 1. One organization, holding all the existing data.
--    EXPECT: a single row, 'Cafe Manager' / 'legacy-cafe'.
select id, name, slug, currency, created_at from public.organizations;

-- 2. Members carried over from user_roles, with exactly one owner.
--    EXPECT: one 'owner'; the rest matching your old user_roles distribution.
select m.role, count(*) as members
from public.org_members m
group by m.role
order by m.role;

-- 3. Nothing orphaned. EXPECT: every count 0.
--    A null org_id row is invisible to every policy -- it reads as data loss.
select 'outlets' as table_name, count(*) as null_org_id from public.outlets where org_id is null
union all select 'categories',        count(*) from public.categories        where org_id is null
union all select 'menu_items',         count(*) from public.menu_items         where org_id is null
union all select 'sales',              count(*) from public.sales              where org_id is null
union all select 'sale_items',         count(*) from public.sale_items         where org_id is null
union all select 'expenses',           count(*) from public.expenses           where org_id is null
union all select 'grocery_purchases',  count(*) from public.grocery_purchases  where org_id is null
union all select 'capital_additions',  count(*) from public.capital_additions  where org_id is null
union all select 'user_outlets',       count(*) from public.user_outlets       where org_id is null
order by table_name;

-- 4. Financial totals unchanged. EXPECT: identical to 00_preflight_snapshot #5.
select
  (select coalesce(sum(total_revenue), 0) from public.sales)             as total_sales,
  (select coalesce(sum(amount), 0)        from public.expenses)          as total_expenses,
  (select coalesce(sum(amount), 0)        from public.capital_additions) as total_capital;

-- 5. The anon hole is closed. EXPECT: zero rows.
--    Before the migration this listed outlets, menu_items, sales, sale_items
--    and expenses -- all readable with no login.
select table_name, privilege_type
from information_schema.role_table_grants
where grantee = 'anon' and table_schema = 'public'
order by table_name;

-- 6. RLS on, everywhere it matters. EXPECT: rls_enabled = true for all rows.
select c.relname as table_name, c.relrowsecurity as rls_enabled
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public'
  and c.relkind = 'r'
  and c.relname in (
    'organizations','org_members','org_invites','profiles','outlets','categories',
    'menu_items','sales','sale_items','expenses','grocery_purchases',
    'capital_additions','user_outlets'
  )
order by c.relname;

-- 7. Policy coverage. EXPECT: 4 per business table, 3 for organizations and
--    profiles, 1 for the deprecated user_roles -- 51 in total. No table 0.
select tablename, count(*) as policies
from pg_policies
where schemaname = 'public'
group by tablename
order by tablename;

-- 8. Every tenant column is indexed. The RLS predicate filters on org_id for
--    every query the app makes; unindexed it seq-scans all tenants' rows.
--    EXPECT: 17 rows -- nine *_org_id_idx, six composite, org_invites_org_id_idx,
--    and org_members_pkey, which is (org_id, user_id).
select tablename, indexname
from pg_indexes
where schemaname = 'public' and indexdef like '%org_id%'
order by tablename, indexname;

-- 9. The helper functions and RPCs the frontend calls.
--    EXPECT: all of these present.
select p.proname, p.prosecdef as security_definer
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in (
    'user_org_ids','is_org_member','has_org_role','is_org_admin','can_write_org',
    'current_org_id','can_access_outlet','shares_org_with','set_org_id',
    'guard_org_id_immutable','guard_last_owner','create_organization',
    'accept_invite','my_organizations','generate_org_slug'
  )
order by p.proname;

-- 10. Triggers that stamp and protect org_id. EXPECT: set_org_id_trg and
--     guard_org_id_trg on each business table.
select c.relname as table_name, t.tgname
from pg_trigger t
join pg_class c on c.oid = t.tgrelid
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and not t.tgisinternal
  and t.tgname in ('set_org_id_trg','guard_org_id_trg','guard_last_owner_trg')
order by c.relname, t.tgname;

-- ---------------------------------------------------------------------------
-- Keep this: the frontend needs nothing from it, but it is the id to use if
-- you ever point a service-role client (such as the Telegram bot) at this data.
-- ---------------------------------------------------------------------------
select id as org_id, name from public.organizations order by created_at;
