\set ON_ERROR_STOP on
create table if not exists public._test_results (
  id serial primary key, name text, passed boolean, detail text
);
truncate public._test_results;

-- The check helpers run AS the simulated tenant role (never SECURITY DEFINER --
-- a definer _check_raises would execute its payload as superuser and bypass the
-- very RLS under test), so those roles need write access to the results table.
grant select, insert on public._test_results to anon, authenticated, service_role;
grant usage, select on all sequences in schema public to anon, authenticated, service_role;

\o /dev/null

create or replace function public._check(_name text, _cond boolean, _detail text default '')
returns void language plpgsql as $$
begin
  insert into public._test_results (name, passed, detail) values (_name, _cond, _detail);
end $$;

-- Assert that a statement fails. Used for the "must be denied" cases.
create or replace function public._check_raises(_name text, _sql text)
returns void language plpgsql as $$
begin
  execute _sql;
  insert into public._test_results (name, passed, detail)
  values (_name, false, 'statement unexpectedly succeeded');
exception when others then
  insert into public._test_results (name, passed, detail)
  values (_name, true, 'denied: ' || sqlerrm);
end $$;

-- ===========================================================================
-- Tenant B signs up through the real onboarding path.
-- ===========================================================================
insert into auth.users (id, email, raw_user_meta_data) values
  ('22222222-2222-2222-2222-222222222222', 'rival@bistro.test', '{"full_name":"Rival Owner"}');

begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","email":"rival@bistro.test"}';
  do $do$ begin perform public.create_organization('Rival Bistro', 'Downtown'); end $do$;
commit;

-- Give tenant B some books of its own.
begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","email":"rival@bistro.test"}';
  insert into public.sales (outlet_id, date, total_revenue, notes)
  select id, '2026-04-01', 1234, 'rival sale' from public.outlets limit 1;
  insert into public.capital_additions (amount, note) values (777, 'rival capital');
commit;

-- ===========================================================================
-- 1. Provisioning worked, and org_id was auto-stamped without the client
--    ever sending it.
-- ===========================================================================
select public._check('B: organization created',
  (select count(*) from public.organizations where slug = 'downtown' or name = 'Rival Bistro') = 1);
select public._check('B: creator is owner',
  exists (select 1 from public.org_members
          where user_id = '22222222-2222-2222-2222-222222222222' and role = 'owner'));
select public._check('B: default categories seeded',
  (select count(*) from public.categories c
    join public.organizations o on o.id = c.org_id where o.name = 'Rival Bistro') = 7);
select public._check('B: first outlet seeded',
  (select count(*) from public.outlets ou
    join public.organizations o on o.id = ou.org_id where o.name = 'Rival Bistro') = 1);
select public._check('B: sale auto-stamped with B org_id',
  (select org_id from public.sales where notes = 'rival sale')
  = (select id from public.organizations where name = 'Rival Bistro'));
select public._check('B: sale landed on B outlet, not A outlet',
  (select o.org_id from public.sales s join public.outlets o on o.id = s.outlet_id
    where s.notes = 'rival sale')
  = (select id from public.organizations where name = 'Rival Bistro'));

-- ===========================================================================
-- 2. Cross-tenant reads: B must not see A's books, and vice versa.
-- ===========================================================================
begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","email":"rival@bistro.test"}';

  select public._check('B cannot read A sales',
    (select count(*) from public.sales where notes like 'Daily sales%') = 0,
    'saw ' || (select count(*) from public.sales where notes like 'Daily sales%')::text);
  select public._check('B cannot read A expenses',
    (select count(*) from public.expenses where notes like 'Daily expenses%') = 0);
  select public._check('B cannot read A outlets',
    (select count(*) from public.outlets where name in ('Link Road', 'Meherpur')) = 0);
  select public._check('B cannot read A menu_items',
    (select count(*) from public.menu_items where name = 'Veg Momo') = 0);
  select public._check('B cannot read A sale_items',
    (select count(*) from public.sale_items where item_name = 'Daily Sales') = 0);
  select public._check('B cannot read A capital_additions',
    (select count(*) from public.capital_additions where note = 'Seed capital') = 0);
  select public._check('B cannot read A groceries',
    (select count(*) from public.grocery_purchases where item_name = 'Flour') = 0);
  select public._check('B cannot read A profiles',
    (select count(*) from public.profiles where email like '%@cafe.test') = 0);
  select public._check('B cannot read A org_members',
    (select count(*) from public.org_members
      where user_id = '50b2bd1b-cbc6-4406-9e6a-df2600cd569b') = 0);
  select public._check('B cannot read A organization row',
    (select count(*) from public.organizations where slug = 'legacy-cafe') = 0);
  select public._check('B cannot read A user_outlets',
    (select count(*) from public.user_outlets
      where user_id = '11111111-1111-1111-1111-111111111111') = 0);
  select public._check('B sees exactly its own sales',
    (select count(*) from public.sales) = 1);
commit;

begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"50b2bd1b-cbc6-4406-9e6a-df2600cd569b","email":"owner@cafe.test"}';
  select public._check('A cannot read B sales',
    (select count(*) from public.sales where notes = 'rival sale') = 0);
  select public._check('A cannot read B capital',
    (select count(*) from public.capital_additions where note = 'rival capital') = 0);
  select public._check('A owner still sees own sales (3)',
    (select count(*) from public.sales) = 3,
    'saw ' || (select count(*) from public.sales)::text);
  select public._check('A owner sees own outlets (2)',
    (select count(*) from public.outlets) = 2);
  select public._check('A owner sees own capital',
    (select count(*) from public.capital_additions where note = 'Seed capital') = 1);
commit;

-- ===========================================================================
-- 3. Cross-tenant writes must be rejected, not silently accepted.
--
-- The target ids are resolved here, as superuser. Resolving them inside the
-- tenant transaction would return NULL (RLS hides them from tenant B), the
-- auto-stamp trigger would fill in B's own org, and the test would pass while
-- proving nothing.
-- ===========================================================================
\o
select id as a_org from public.organizations where slug = 'legacy-cafe' \gset
select id as b_org from public.organizations where name = 'Rival Bistro' \gset
\o /dev/null

begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","email":"rival@bistro.test"}';

  select public._check_raises('B cannot insert a sale into A org',
    'insert into public.sales (org_id, outlet_id, date, total_revenue) values (''' || :'a_org' || ''', ''0c48dd24-4200-4215-884d-72d62b4af8e5'', ''2026-04-02'', 1)');

  select public._check_raises('B cannot insert an outlet into A org',
    'insert into public.outlets (org_id, name) values (''' || :'a_org' || ''', ''sneaky'')');

  select public._check_raises('B cannot insert a menu item into A org',
    'insert into public.menu_items (org_id, name, price) values (''' || :'a_org' || ''', ''sneaky item'', 1)');

  select public._check_raises('B cannot insert capital into A org',
    'insert into public.capital_additions (org_id, amount) values (''' || :'a_org' || ''', 999)');

  select public._check_raises('B cannot add itself to A org',
    'insert into public.org_members (org_id, user_id, role) values (''' || :'a_org' || ''', ''22222222-2222-2222-2222-222222222222'', ''owner'')');

  select public._check_raises('B cannot invite itself into A org',
    'insert into public.org_invites (org_id, email, role) values (''' || :'a_org' || ''', ''rival@bistro.test'', ''admin'')');

  select public._check_raises('B cannot move its own sale into A org',
    'update public.sales set org_id = ''' || :'a_org' || ''' where notes = ''rival sale''');

  select public._check_raises('B cannot attach a line item to an A sale',
    'insert into public.sale_items (sale_id, item_name, quantity, price) values (''9a965362-2e3e-4638-96fd-425134ff11a2'', ''x'', 1, 1)');

  -- Silent no-ops are as bad as writes: confirm nothing changed.
  select public._check('B update of A sales affected nothing',
    (select count(*) from public.sales where notes = 'hacked') = 0);
commit;

begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","email":"rival@bistro.test"}';
  update public.sales set total_revenue = 0 where notes like 'Daily sales%';
  update public.outlets set name = 'hacked' where name = 'Link Road';
  delete from public.sales where notes like 'Daily sales%';
  delete from public.outlets where name = 'Meherpur';
commit;
select public._check('A sales survived B update attempt',
  (select total_revenue from public.sales where notes = 'Daily sales - Meherpur') = 730);
select public._check('A outlet survived B rename attempt',
  exists (select 1 from public.outlets where name = 'Link Road'));
select public._check('A sales survived B delete attempt',
  (select count(*) from public.sales where notes like 'Daily sales%') = 2);
select public._check('A outlet survived B delete attempt',
  exists (select 1 from public.outlets where name = 'Meherpur'));

-- ===========================================================================
-- 4. The anon hole is closed.
-- ===========================================================================
begin;
  set local role anon;
  select public._check_raises('anon cannot read sales', 'select count(*) from public.sales');
  select public._check_raises('anon cannot read outlets', 'select count(*) from public.outlets');
  select public._check_raises('anon cannot read menu_items', 'select count(*) from public.menu_items');
  select public._check_raises('anon cannot read expenses', 'select count(*) from public.expenses');
  select public._check_raises('anon cannot read sale_items', 'select count(*) from public.sale_items');
  select public._check_raises('anon cannot read organizations', 'select count(*) from public.organizations');
commit;

-- ===========================================================================
-- 5. Outlet-level scoping inside one tenant (staff assigned to Meherpur only).
-- ===========================================================================
begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","email":"staff@cafe.test"}';
  select public._check('staff sees only assigned outlet sales',
    (select count(*) from public.sales where notes like 'Daily sales%') = 1,
    'saw ' || (select count(*) from public.sales where notes like 'Daily sales%')::text);
  select public._check('staff cannot see other outlet revenue',
    (select count(*) from public.sales where notes = 'Daily sales - Link Road') = 0);
  select public._check('staff can still read org menu_items',
    (select count(*) from public.menu_items) = 2);
  select public._check_raises('staff cannot create an outlet',
    'insert into public.outlets (name) values (''staff outlet'')');
  select public._check_raises('staff cannot add an expense (write role required)',
    format('insert into public.expenses (outlet_id, amount, date) values (%L, 5, ''2026-04-03'')',
      '0c48dd24-4200-4215-884d-72d62b4af8e5'));
  select public._check_raises('staff cannot add capital',
    'insert into public.capital_additions (amount) values (1)');
commit;

-- Staff CAN record a sale at their own outlet (they work the till).
begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","email":"staff@cafe.test"}';
  insert into public.sales (outlet_id, date, total_revenue, notes)
  values ('0c48dd24-4200-4215-884d-72d62b4af8e5', '2026-04-04', 100, 'staff till sale');
commit;
select public._check('staff can record a sale at own outlet',
  exists (select 1 from public.sales where notes = 'staff till sale'));

begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","email":"staff@cafe.test"}';
  select public._check_raises('staff cannot record a sale at an unassigned outlet',
    format('insert into public.sales (outlet_id, date, total_revenue) values (%L, ''2026-04-05'', 1)',
      '1e15cc8c-5376-4ff1-9c84-17767d8d91d0'));
commit;

-- ===========================================================================
-- 6. Integrity guards.
-- ===========================================================================
begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"50b2bd1b-cbc6-4406-9e6a-df2600cd569b","email":"owner@cafe.test"}';
  select public._check_raises('last owner cannot be demoted',
    'update public.org_members set role = ''staff'' where user_id = ''50b2bd1b-cbc6-4406-9e6a-df2600cd569b''');
  select public._check_raises('last owner cannot be deleted',
    'delete from public.org_members where user_id = ''50b2bd1b-cbc6-4406-9e6a-df2600cd569b''');
commit;

-- org_id immutability holds even within a single tenant.
begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"50b2bd1b-cbc6-4406-9e6a-df2600cd569b","email":"owner@cafe.test"}';
  select public._check_raises('org_id is immutable',
    'update public.outlets set org_id = ''' || :'b_org' || ''' where name = ''Link Road''');
commit;

-- ===========================================================================
-- 7. Invite flow.
-- ===========================================================================
insert into auth.users (id, email, raw_user_meta_data) values
  ('33333333-3333-3333-3333-333333333333', 'newhire@cafe.test', '{"full_name":"New Hire"}');

begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"50b2bd1b-cbc6-4406-9e6a-df2600cd569b","email":"owner@cafe.test"}';
  insert into public.org_invites (org_id, email, role, token, outlet_ids)
  values (
    (select id from public.organizations where slug = 'legacy-cafe'),
    'newhire@cafe.test', 'outlet_manager', 'test-token-abc',
    array['1e15cc8c-5376-4ff1-9c84-17767d8d91d0'::uuid]
  );
commit;

-- Wrong recipient cannot redeem a leaked token.
begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","email":"rival@bistro.test"}';
  select public._check_raises('leaked invite token is email-bound',
    'select public.accept_invite(''test-token-abc'')');
commit;

begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"33333333-3333-3333-3333-333333333333","email":"newhire@cafe.test"}';
  do $do$ begin perform public.accept_invite('test-token-abc'); end $do$;
commit;

select public._check('invited user joined org A',
  exists (select 1 from public.org_members m
          join public.organizations o on o.id = m.org_id
          where m.user_id = '33333333-3333-3333-3333-333333333333' and o.slug = 'legacy-cafe'));
select public._check('invited user got the invited role',
  (select role from public.org_members
    where user_id = '33333333-3333-3333-3333-333333333333') = 'outlet_manager');
select public._check('invited user got outlet assignment',
  exists (select 1 from public.user_outlets
          where user_id = '33333333-3333-3333-3333-333333333333'
            and outlet_id = '1e15cc8c-5376-4ff1-9c84-17767d8d91d0'));

begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"33333333-3333-3333-3333-333333333333","email":"newhire@cafe.test"}';
  select public._check_raises('invite cannot be reused',
    'select public.accept_invite(''test-token-abc'')');
  select public._check('invited manager sees only assigned outlet',
    (select count(*) from public.sales where notes = 'Daily sales - Link Road') = 1);
  select public._check('invited manager cannot see B data',
    (select count(*) from public.sales where notes = 'rival sale') = 0);
commit;

-- ===========================================================================
-- 8. A signed-up user with no organization sees nothing and cannot write.
-- ===========================================================================
insert into auth.users (id, email) values
  ('44444444-4444-4444-4444-444444444444', 'stranger@nowhere.test');

begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"44444444-4444-4444-4444-444444444444","email":"stranger@nowhere.test"}';
  select public._check('orphan user sees no sales',   (select count(*) from public.sales) = 0);
  select public._check('orphan user sees no outlets', (select count(*) from public.outlets) = 0);
  select public._check('orphan user sees no orgs',    (select count(*) from public.organizations) = 0);
  select public._check('orphan user my_organizations is empty',
    (select count(*) from public.my_organizations()) = 0);
  select public._check_raises('orphan user cannot insert a sale',
    'insert into public.sales (date, total_revenue) values (''2026-04-06'', 1)');
commit;

-- ===========================================================================
-- 9. The Telegram bot's access pattern (service_role).
--
-- The bot connects with the service role key: it BYPASSES RLS entirely, and
-- auth.uid() is NULL. It inserts sales/sale_items/expenses with an outlet_id
-- and no org_id. Before org_id could be derived from the outlet, every one of
-- these inserts failed with "no organization for user" -- the migration would
-- have taken the bot down the moment it ran.
--
-- These cases pin that behaviour down. They are about the write path working at
-- all; the bot is responsible for scoping its own reads (CAFE_ORG_ID), because
-- bypassing RLS means the database cannot do it for it.
-- ===========================================================================
\o
select id as a_org2 from public.organizations where slug = 'legacy-cafe' \gset
\o /dev/null

begin;
  set local role service_role;

  -- No org_id supplied, only an outlet: must be derived from the outlet.
  insert into public.sales (outlet_id, date, total_revenue, notes)
  values ('0c48dd24-4200-4215-884d-72d62b4af8e5', '2026-04-10', 555, 'bot sale');

  insert into public.sale_items (sale_id, item_name, quantity, price)
  select id, 'Veg Momo', 2, 30 from public.sales where notes = 'bot sale';

  insert into public.expenses (outlet_id, amount, date, notes)
  values ('0c48dd24-4200-4215-884d-72d62b4af8e5', 111, '2026-04-10', 'bot expense');
commit;

select public._check('bot sale insert succeeds without org_id',
  exists (select 1 from public.sales where notes = 'bot sale'));
select public._check('bot sale got org_id derived from its outlet',
  (select org_id from public.sales where notes = 'bot sale') = :'a_org2'::uuid);
select public._check('bot sale_item got org_id derived from its parent sale',
  (select si.org_id from public.sale_items si
     join public.sales s on s.id = si.sale_id
    where s.notes = 'bot sale') = :'a_org2'::uuid);
select public._check('bot expense got org_id derived from its outlet',
  (select org_id from public.expenses where notes = 'bot expense') = :'a_org2'::uuid);

-- A service-role insert that names no outlet still has to be refused, rather
-- than silently landing in an arbitrary organization.
begin;
  set local role service_role;
  select public._check_raises('service_role insert with no outlet and no org is refused',
    'insert into public.sales (date, total_revenue, notes) values (''2026-04-11'', 1, ''orphan bot sale'')');
commit;

-- Explicit org_id from the service role is honoured (a second bot instance).
begin;
  set local role service_role;
  insert into public.sales (org_id, outlet_id, date, total_revenue, notes)
  select o.id, ou.id, '2026-04-12', 222, 'bot sale B'
  from public.organizations o
  join public.outlets ou on ou.org_id = o.id
  where o.name = 'Rival Bistro'
  limit 1;
commit;

select public._check('second bot instance writes to its own org',
  (select o.name from public.sales s join public.organizations o on o.id = s.org_id
    where s.notes = 'bot sale B') = 'Rival Bistro');

-- And the derived org must still respect RLS for ordinary browser clients: a
-- member of B naming an outlet of A must be refused, not quietly redirected.
begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","email":"rival@bistro.test"}';
  select public._check_raises('derivation does not let B write via an A outlet',
    'insert into public.sales (outlet_id, date, total_revenue, notes) values (''0c48dd24-4200-4215-884d-72d62b4af8e5'', ''2026-04-13'', 1, ''cross via outlet'')');
commit;

select public._check('no cross-tenant row was created via outlet derivation',
  (select count(*) from public.sales where notes = 'cross via outlet') = 0);

-- ===========================================================================
-- 10. One organization per user.
--
-- Each business has its own owner and staff, and none knows the others exist,
-- so the app has no switcher. A second membership would therefore be
-- unreachable -- and worse, whichever row came back first would decide which
-- business the user saw. Both provisioning paths must refuse it outright.
-- ===========================================================================
begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","email":"rival@bistro.test"}';
  select public._check_raises('owner cannot create a second organization',
    'select public.create_organization(''Second Bistro'', ''Uptown'')');
commit;

select public._check('no second organization was created',
  (select count(*) from public.organizations where name = 'Second Bistro') = 0);
select public._check('rival owner still has exactly one membership',
  (select count(*) from public.org_members
    where user_id = '22222222-2222-2222-2222-222222222222') = 1);

-- An invite to a user who already belongs elsewhere must be refused, not
-- silently move them: they may be the last admin of the business they are in.
begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"50b2bd1b-cbc6-4406-9e6a-df2600cd569b","email":"owner@cafe.test"}';
  insert into public.org_invites (org_id, email, role, token)
  values (:'a_org', 'rival@bistro.test', 'staff', 'poach-token');
commit;

begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","email":"rival@bistro.test"}';
  select public._check_raises('invite refused for a user who already has a business',
    'select public.accept_invite(''poach-token'')');
commit;

select public._check('poached invite did not move the user',
  (select o.name from public.org_members m
     join public.organizations o on o.id = m.org_id
    where m.user_id = '22222222-2222-2222-2222-222222222222') = 'Rival Bistro');
select public._check('poached invite left the user with one membership',
  (select count(*) from public.org_members
    where user_id = '22222222-2222-2222-2222-222222222222') = 1);

-- The unique index is the backstop if either guard is ever bypassed.
begin;
  set local role postgres;
  select public._check_raises('unique index blocks a direct second membership',
    format('insert into public.org_members (org_id, user_id, role) values (%L, %L, ''staff'')',
      (select id from public.organizations where slug = 'legacy-cafe'),
      '22222222-2222-2222-2222-222222222222'));
commit;

-- An invite to the org a user is ALREADY in is a role change, and must work.
begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"50b2bd1b-cbc6-4406-9e6a-df2600cd569b","email":"owner@cafe.test"}';
  insert into public.org_invites (org_id, email, role, token)
  values (:'a_org', 'newhire@cafe.test', 'admin', 'promote-token');
commit;

begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"33333333-3333-3333-3333-333333333333","email":"newhire@cafe.test"}';
  do $do$ begin perform public.accept_invite('promote-token'); end $do$;
commit;

select public._check('re-invite within the same org changes the role',
  (select role from public.org_members
    where user_id = '33333333-3333-3333-3333-333333333333') = 'admin');

-- my_organization() returns the caller's single business, and nothing for an
-- account with none.
begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","email":"rival@bistro.test"}';
  select public._check('my_organization returns exactly one row',
    (select count(*) from public.my_organization()) = 1);
  select public._check('my_organization returns the caller''s own business',
    (select name from public.my_organization()) = 'Rival Bistro');
commit;

begin;
  set local role authenticated;
  set local request.jwt.claims = '{"sub":"44444444-4444-4444-4444-444444444444","email":"stranger@nowhere.test"}';
  select public._check('my_organization is empty for an account with no business',
    (select count(*) from public.my_organization()) = 0);
commit;

-- ===========================================================================
-- Report
-- ===========================================================================
\o
\echo ''
\echo '================ RESULTS ================'
select case when passed then 'PASS' else 'FAIL' end as status, name, detail
from public._test_results order by id;
\echo ''
select count(*) filter (where passed) as passed,
       count(*) filter (where not passed) as failed,
       count(*) as total
from public._test_results;
