-- Legacy production-shaped data: one business, two outlets, an admin + a staff.
insert into auth.users (id, email, raw_user_meta_data) values
  ('50b2bd1b-cbc6-4406-9e6a-df2600cd569b', 'owner@cafe.test',  '{"full_name":"Cafe Owner"}'),
  ('11111111-1111-1111-1111-111111111111', 'staff@cafe.test',  '{"full_name":"Cafe Staff"}');

insert into public.profiles (id, full_name, email) values
  ('50b2bd1b-cbc6-4406-9e6a-df2600cd569b', 'Cafe Owner', 'owner@cafe.test'),
  ('11111111-1111-1111-1111-111111111111', 'Cafe Staff', 'staff@cafe.test');

insert into public.user_roles (user_id, role) values
  ('50b2bd1b-cbc6-4406-9e6a-df2600cd569b', 'admin'),
  ('11111111-1111-1111-1111-111111111111', 'staff');

insert into public.outlets (id, name, address, phone) values
  ('1e15cc8c-5376-4ff1-9c84-17767d8d91d0', 'Link Road', 'Link Road', ''),
  ('0c48dd24-4200-4215-884d-72d62b4af8e5', 'Meherpur', 'Meherpur', '');

insert into public.user_outlets (user_id, outlet_id) values
  ('11111111-1111-1111-1111-111111111111', '0c48dd24-4200-4215-884d-72d62b4af8e5');

insert into public.categories (id, name, type) values
  ('aaaaaaaa-0000-0000-0000-000000000001', 'Groceries', 'expense');

insert into public.menu_items (name, price) values ('Veg Momo', 30.00), ('Chicken Momo', 50.00);

insert into public.sales (id, outlet_id, date, total_revenue, notes, created_by) values
  ('9a965362-2e3e-4638-96fd-425134ff11a2', '0c48dd24-4200-4215-884d-72d62b4af8e5',
   '2026-03-24', 730, 'Daily sales - Meherpur', '50b2bd1b-cbc6-4406-9e6a-df2600cd569b'),
  ('9a965362-2e3e-4638-96fd-425134ff11a3', '1e15cc8c-5376-4ff1-9c84-17767d8d91d0',
   '2026-03-25', 420, 'Daily sales - Link Road', '50b2bd1b-cbc6-4406-9e6a-df2600cd569b');

insert into public.sale_items (sale_id, item_name, quantity, price) values
  ('9a965362-2e3e-4638-96fd-425134ff11a2', 'Daily Sales', 1, 730),
  ('9a965362-2e3e-4638-96fd-425134ff11a3', 'Daily Sales', 1, 420);

insert into public.expenses (outlet_id, category_id, amount, date, notes, created_by) values
  ('0c48dd24-4200-4215-884d-72d62b4af8e5', 'aaaaaaaa-0000-0000-0000-000000000001',
   567, '2026-03-24', 'Daily expenses - Meherpur', '50b2bd1b-cbc6-4406-9e6a-df2600cd569b');

insert into public.grocery_purchases (outlet_id, item_name, quantity, unit, cost, date, created_by) values
  ('0c48dd24-4200-4215-884d-72d62b4af8e5', 'Flour', 10, 'kg', 400, '2026-03-24',
   '50b2bd1b-cbc6-4406-9e6a-df2600cd569b');

insert into public.capital_additions (amount, note, date, created_by) values
  (50000, 'Seed capital', '2026-03-01', '50b2bd1b-cbc6-4406-9e6a-df2600cd569b');

-- An orphan sale whose outlet was deleted: exercises the backfill fallback.
insert into public.sales (outlet_id, date, total_revenue, notes) values (null, '2026-03-26', 99, 'orphan');
