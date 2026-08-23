-- Replica of the live cafe-connect schema as it stands BEFORE the tenant work.
-- Column shapes taken from live PostgREST responses; policies reproduce the
-- observed behaviour (anon can read the business tables).
create extension if not exists pgcrypto;

-- Roles are cluster-wide; create only if this cluster lacks them.
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon nologin;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated nologin;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then
    create role service_role nologin bypassrls;
  end if;
end
$$;
grant usage on schema public to anon, authenticated, service_role;

-- ---- Supabase auth shim -----------------------------------------------------
create schema if not exists auth;
create table auth.users (
  id uuid primary key default gen_random_uuid(),
  email text unique,
  raw_user_meta_data jsonb default '{}'::jsonb,
  created_at timestamptz default now()
);

-- Must tolerate the claim being absent or empty, which is the case for the
-- service_role connection the Telegram bot uses. The real Supabase
-- implementation is defensive here; a shim that throws instead would make
-- service-role tests fail with a JSON parse error and mask what is really
-- being tested.
create or replace function auth.uid() returns uuid
language sql stable as $$
  select nullif(
    nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub',
    ''
  )::uuid
$$;

create or replace function auth.jwt() returns jsonb
language sql stable as $$
  select coalesce(
    nullif(current_setting('request.jwt.claims', true), '')::jsonb,
    '{}'::jsonb
  )
$$;

-- ---- App schema -------------------------------------------------------------
create type public.app_role as enum ('admin', 'outlet_manager', 'staff');

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text,
  email text,
  created_at timestamptz not null default now()
);

create table public.user_roles (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  role public.app_role not null,
  unique (user_id, role)
);

create table public.outlets (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  address text,
  phone text,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table public.user_outlets (
  user_id uuid not null references auth.users(id) on delete cascade,
  outlet_id uuid not null references public.outlets(id) on delete cascade,
  primary key (user_id, outlet_id)
);

create table public.categories (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  type text not null default 'expense',
  created_at timestamptz not null default now()
);

create table public.menu_items (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  price numeric(10,2) not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table public.sales (
  id uuid primary key default gen_random_uuid(),
  outlet_id uuid references public.outlets(id) on delete cascade,
  date date not null default current_date,
  total_revenue numeric not null default 0,
  notes text,
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);

create table public.sale_items (
  id uuid primary key default gen_random_uuid(),
  sale_id uuid references public.sales(id) on delete cascade,
  item_name text not null,
  quantity numeric not null default 1,
  price numeric not null default 0
);

create table public.expenses (
  id uuid primary key default gen_random_uuid(),
  outlet_id uuid references public.outlets(id) on delete cascade,
  category_id uuid references public.categories(id),
  amount numeric not null default 0,
  date date not null default current_date,
  notes text,
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);

create table public.grocery_purchases (
  id uuid primary key default gen_random_uuid(),
  outlet_id uuid references public.outlets(id) on delete cascade,
  item_name text not null,
  quantity numeric not null default 0,
  unit text,
  cost numeric not null default 0,
  date date not null default current_date,
  notes text,
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);

create table public.capital_additions (
  id uuid primary key default gen_random_uuid(),
  amount numeric not null,
  note text,
  date date not null default current_date,
  created_at timestamptz not null default now(),
  created_by uuid references auth.users(id)
);

create or replace function public.has_role(_user_id uuid, _role public.app_role)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.user_roles where user_id = _user_id and role = _role)
$$;

-- Supabase default grants. The ALTER DEFAULT PRIVILEGES part matters for
-- fidelity: on a real project it means tables created by a later migration are
-- granted to the API roles automatically, which is why a migration can revoke
-- from anon without having to grant to service_role first.
grant select, insert, update, delete on all tables in schema public to anon, authenticated, service_role;
alter default privileges in schema public
  grant select, insert, update, delete on tables to anon, authenticated, service_role;

-- Observed live policy state: anon reads the business tables, and
-- capital_additions is readable by any authenticated user.
alter table public.outlets    enable row level security;
alter table public.menu_items enable row level security;
alter table public.sales      enable row level security;
alter table public.sale_items enable row level security;
alter table public.expenses   enable row level security;
create policy "public read outlets"    on public.outlets    for select using (true);
create policy "public read menu_items" on public.menu_items for select using (true);
create policy "public read sales"      on public.sales      for select using (true);
create policy "public read sale_items" on public.sale_items for select using (true);
create policy "public read expenses"   on public.expenses   for select using (true);
create policy "auth write sales"       on public.sales      for insert to authenticated with check (true);
create policy "auth write sale_items"  on public.sale_items for insert to authenticated with check (true);
create policy "auth write expenses"    on public.expenses   for insert to authenticated with check (true);

alter table public.capital_additions enable row level security;
create policy "Authenticated users can view capital additions"
  on public.capital_additions for select to authenticated using (true);
create policy "Admins can insert capital additions"
  on public.capital_additions for insert to authenticated
  with check (public.has_role(auth.uid(), 'admin'));

alter table public.profiles     enable row level security;
alter table public.user_roles   enable row level security;
alter table public.user_outlets enable row level security;
alter table public.categories   enable row level security;
create policy "read profiles"     on public.profiles     for select to authenticated using (true);
create policy "read roles"        on public.user_roles   for select to authenticated using (true);
create policy "read user_outlets" on public.user_outlets for select to authenticated using (true);
create policy "read categories"   on public.categories   for select to authenticated using (true);
