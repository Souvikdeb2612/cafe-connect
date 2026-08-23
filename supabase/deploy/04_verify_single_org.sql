-- ============================================================================
-- Verify the one-user-one-organization rule. Run after 03_apply_single_org.sql.
-- One query, one result set. All four checks must say PASS.
-- ============================================================================
with checks as (
  select 1 as n, 'users with >1 organization' as check_name,
    (select count(*)::text from (
       select user_id from public.org_members group by user_id having count(*) > 1
     ) d) as actual, '0' as expected
  union all select 2, 'unique index present',
    (select count(*)::text from pg_indexes
      where schemaname = 'public'
        and indexname = 'org_members_one_org_per_user_idx'), '1'
  union all select 3, 'my_organization() exists',
    (select count(*)::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname = 'my_organization'), '1'
  union all select 4, 'members unchanged',
    (select count(*)::text from public.org_members), '2'
)
select n, check_name, actual, expected,
       case when actual = expected then 'PASS' else 'FAIL' end as status
from checks order by n;
