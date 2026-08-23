-- ============================================================================
-- Pre-flight snapshot. Run this FIRST and keep the output.
--
-- 01_apply_all.sql drops every existing policy on the affected tables. Their
-- definitions live only in the database -- they were created through the
-- dashboard, not in this repo -- so this is the only record of what was there.
-- A restored backup brings them back, but you cannot diff against something you
-- never captured.
--
-- Project: https://supabase.com/dashboard/project/rfzcqgrjtjsckbzgaowi/sql/new
-- ============================================================================

-- 1. Every current policy. Save the result set.
select schemaname, tablename, policyname, permissive, roles, cmd, qual, with_check
from pg_policies
where schemaname = 'public'
order by tablename, policyname;

-- 2. Which tables have RLS on at all. Anything 'f' here is readable by whoever
--    holds a grant, policies or no policies.
select c.relname as table_name, c.relrowsecurity as rls_enabled
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind = 'r'
order by c.relname;

-- 3. What the anon role can currently reach. This is the live exposure: these
--    tables are readable from the deployed URL with no login.
select table_name, string_agg(privilege_type, ', ' order by privilege_type) as privileges
from information_schema.role_table_grants
where grantee = 'anon' and table_schema = 'public'
group by table_name
order by table_name;

-- 4. Row counts, to compare against after the migration. Nothing should change.
select 'outlets' as table_name, count(*) from public.outlets
union all select 'categories', count(*) from public.categories
union all select 'menu_items', count(*) from public.menu_items
union all select 'sales', count(*) from public.sales
union all select 'sale_items', count(*) from public.sale_items
union all select 'expenses', count(*) from public.expenses
union all select 'grocery_purchases', count(*) from public.grocery_purchases
union all select 'capital_additions', count(*) from public.capital_additions
union all select 'user_outlets', count(*) from public.user_outlets
union all select 'user_roles', count(*) from public.user_roles
union all select 'profiles', count(*) from public.profiles
order by table_name;

-- 5. Financial totals. The migration must not move a single rupee; compare
--    these exact numbers afterwards.
select
  (select coalesce(sum(total_revenue), 0) from public.sales)            as total_sales,
  (select coalesce(sum(amount), 0)        from public.expenses)         as total_expenses,
  (select coalesce(sum(amount), 0)        from public.capital_additions) as total_capital;

-- 6. Existing role assignments, which become org_members rows.
select ur.role, count(*) as users
from public.user_roles ur
group by ur.role
order by ur.role;
