-- ============================================================================
-- Derive org_id from a row's parent instead of only from the caller.
--
-- The Telegram bot (cafe-connect-telegram-bot/) connects with the service role
-- key. That bypasses RLS, so no policy blocks it -- but it also means auth.uid()
-- is NULL, and the bot inserts sales/sale_items/expenses with an outlet_id and
-- no org_id. Under the original set_org_id() every one of those inserts would
-- fail with "no organization for user", taking the bot down.
--
-- A row that names an outlet, or a parent sale, already says which organization
-- it belongs to. Read it from there first and fall back to the caller's
-- membership only when there is nothing to derive from.
--
-- This does not widen what a browser client can do: the RLS with-check still
-- validates the derived org_id against the caller's memberships, so deriving a
-- foreign org from a foreign outlet fails the policy just as before.
--
-- Idempotent: safe to re-run.
-- ============================================================================

create or replace function public.set_org_id()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  rec     jsonb;
  derived uuid;
begin
  if new.org_id is not null then
    return new;
  end if;

  rec := to_jsonb(new);

  -- 1. The outlet the row belongs to.
  if rec ? 'outlet_id' and nullif(rec ->> 'outlet_id', '') is not null then
    select org_id into derived
    from public.outlets
    where id = (rec ->> 'outlet_id')::uuid;
  end if;

  -- 2. The parent sale, for sale_items.
  if derived is null and rec ? 'sale_id' and nullif(rec ->> 'sale_id', '') is not null then
    select org_id into derived
    from public.sales
    where id = (rec ->> 'sale_id')::uuid;
  end if;

  -- 3. The caller's own organization.
  if derived is null then
    derived := public.current_org_id();
  end if;

  if derived is null then
    raise exception
      'cannot determine organization for insert into % (auth.uid() = %)',
      tg_table_name, auth.uid()
      using hint = 'Supply org_id explicitly, or reference an outlet that belongs to one.';
  end if;

  new.org_id := derived;
  return new;
end
$$;
