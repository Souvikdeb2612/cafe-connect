# Multi-tenancy

The app used to describe one restaurant business. It now describes many, each
isolated from the others. An **organization** is the tenant: one business, with
its own outlets, menu, categories, sales, expenses and capital.

```
organization
├── org_members       (who may see it, and as what role)
├── org_invites       (how someone new joins)
├── outlets
│   └── user_outlets  (which outlets a non-admin member may see)
├── categories, menu_items
└── sales ─ sale_items, expenses, capital_additions
```

## Roles

Roles are per organization, not global. The same person can be an owner of one
business and staff at another.

| Role | Sales | Expenses / groceries | Outlets, menu, members, capital | Notes |
|---|---|---|---|---|
| `owner` | yes | yes | yes | Cannot be removed while the last one |
| `admin` | yes | yes | yes | Sees every outlet |
| `outlet_manager` | yes | yes | no | Limited to assigned outlets |
| `staff` | record only | no | no | Limited to assigned outlets |

`user_outlets` restricts non-admin members to specific outlets. **A member with
no assignments sees every outlet in their organization** — without that
fallback, every existing staff account would have opened to an empty app the
moment this shipped. Assign outlets to tighten.

## Where the boundary actually is

In the database, in `20260820120200_rls_policies.sql`. Not in the React code.

The publishable Supabase key is in the JS bundle, so anyone can issue arbitrary
PostgREST queries against the project. The `.eq("org_id", …)` calls in the
frontend are for correctness of what's displayed (a two-business owner should
not see both businesses merged) and for query performance — they are not a
security control. Removing one is a bug; it is not a breach.

Load-bearing details, each of which is a way to get this wrong:

- **`SECURITY DEFINER` helpers.** `user_org_ids()`, `is_org_member()` and
  friends bypass RLS deliberately. A policy on `org_members` that reads
  `org_members` under RLS recurses forever; routing every membership lookup
  through a definer function is what makes the policy set terminate.
- **`with check` on every UPDATE.** `using` alone controls which rows may be
  targeted, not what they may become — a member could otherwise move a row's
  `org_id` and hand their data to another tenant.
- **`org_id` is immutable.** A trigger enforces it, because a user who belongs
  to two organizations passes the `with check` in both directions.
- **`org_id` is stamped server-side** by a `before insert` trigger, so the
  client is never trusted to send it and cannot send a foreign one.
- **Indexes on `org_id`** are not optional. The RLS predicate filters on it for
  every query the app makes; unindexed, each read seq-scans every tenant's rows.
- **Provisioning is one transaction.** `create_organization()` writes the
  organization and its owner membership together. Split into two client calls, a
  failed second call leaves an organization with no members — invisible to every
  policy, impossible to join or delete.

## Two pre-existing security bugs these migrations close

1. **Unauthenticated read of the whole business.** `anon` held SELECT on
   `outlets`, `menu_items`, `sales`, `sale_items` and `expenses`. Real rows —
   revenue figures, outlet names, `created_by` user ids — came back with only
   the publishable key, no login. `20260820120200` revokes `anon`.
2. **`capital_additions` was readable by every authenticated user**
   (`for select … using (true)`), so any signed-up account could read the
   business's funding history.

Because these were live, treat the data as having been exposed and rotate
anything sensitive that leaked through it.

## The Telegram bot

Not part of the deploy path — users work in the dashboard directly. Recorded
here because the code is in the repo and the constraints bite the moment anyone
points a service-role client at this data again.

`cafe-connect-telegram-bot/` does not play by the same rules as the browser: it
connects with the **service role key**, which bypasses row level security
completely.

Two consequences:

1. **RLS will not scope its reads.** It now requires a `CAFE_ORG_ID`
   environment variable and filters every query by it. There is deliberately no
   default — without one, `/funds` would sum every tenant's books and duplicate
   detection would match against other businesses' rows. One bot instance
   serves one business; run a second instance with its own token and org id to
   serve another.
2. **It cannot supply `org_id` from a session,** because `auth.uid()` is NULL
   under the service role. `20260820120400_derive_org_from_parent.sql` derives
   `org_id` from the row's outlet, or its parent sale, before falling back to
   the caller's membership. That migration is applied regardless of the bot:
   without it, any service-role insert fails with "no organization for user"
   once `org_id` is NOT NULL.

If the bot process is still running when the migrations land, its **writes keep
working** on the strength of that derivation. Only its reads degrade, and only
once a second business exists — `/funds` would sum across tenants, since
nothing scopes a service-role query for it. Set `CAFE_ORG_ID` if you bring it
back.

Deriving from the parent does not widen browser access: the RLS with-check still
validates the derived `org_id` against the caller's memberships, so a member of
one business naming another's outlet is refused rather than redirected. There is
a test for exactly that.

## Applying this

Order matters. The frontend queries `org_id`, `org_members` and
`my_organizations()`; deploying it before the migrations breaks every page.

Everything below runs in the SQL editor of the project the app points at:
<https://supabase.com/dashboard/project/rfzcqgrjtjsckbzgaowi/sql/new>

Use the ready-made bundle in `supabase/deploy/` rather than the raw migrations.

1. **Back up.** Supabase dashboard → Database → Backups. The migrations rewrite
   every business table and drop existing policies.
2. **Run `supabase/deploy/00_preflight_snapshot.sql`** and keep the output. It
   captures the existing policies — which live only in the database, having been
   created through the dashboard — plus row counts and financial totals to
   compare against afterwards.
3. **Run `supabase/deploy/01_apply_all.sql`.** All five migrations wrapped in a
   single transaction, so either the whole tenant boundary lands or none of it
   does. Applying them separately leaves a window where `org_id` exists but the
   policies protecting it do not, and in that window every tenant can read
   every other tenant. Idempotent; safe to re-run.
4. **Run `supabase/deploy/02_verify.sql`.** Ten checks, each stating its
   expected answer: one organization, one owner, zero null `org_id` anywhere,
   financial totals unchanged from step 2, no `anon` grants left, RLS on
   everywhere, policy and index coverage, and the functions and triggers the
   frontend calls. If one disagrees, restore the backup rather than deploying
   on top of it.
5. **Set the frontend env vars** in Vercel — `VITE_SUPABASE_URL` and
   `VITE_SUPABASE_PUBLISHABLE_DEFAULT_KEY`. These used to be hardcoded in
   `src/integrations/supabase/client.ts`; it now throws when they are missing
   rather than silently falling back to a baked-in project. **The build fails
   without them.**
6. **Deploy the frontend**, then merge.
7. **Smoke test as the existing owner:** sales, expenses and outlets all still
   present; dashboard totals match step 2; Team screen lists the existing
   members. Then create a second business from the org switcher and confirm it
   opens empty.

#### Why not `supabase db push`

`supabase/migrations/` also holds `20260401_create_capital_additions.sql` and
`20260703_merge_groceries_into_expenses.sql`, both already applied to production
by hand. With no CLI migration-history table on the project, `db push` replays
them: the first fails on `relation "capital_additions" already exists`, and the
second would re-run the groceries merge and duplicate expense rows. You would
need `supabase migration repair --status applied` on those two first. The SQL
editor avoids the whole question.

## Rollback

Restore the backup from step 1. Because `01_apply_all.sql` is a single
transaction, a failure part-way through rolls itself back and leaves the
database untouched — the backup is for problems found *after* a successful
apply. The dropped policies are not recorded anywhere, which is what the
snapshot in step 2 is for. `public.user_roles` is left intact and unread, so
role data survives a rollback.

## Testing

```bash
./supabase/tests/run_tests.sh    # needs: brew install postgresql@18
```

Builds a throwaway cluster, replays a replica of the pre-migration production
schema, applies the migrations twice (idempotency), then asserts 73 checks:
cross-tenant reads, cross-tenant writes, the `anon` hole, outlet scoping,
`org_id` immutability, the last-owner guard, invite binding and reuse, the
no-organization case, and the bot's service-role write path. Touches nothing
remote.

It talks to `pg_policies` and real roles rather than mocking, so it catches the
mistakes that matter here — a policy that reads permissive, an `UPDATE` missing
its `with check`.

Two traps worth knowing, both of which produced tests that passed for the wrong
reason during this work:

- `SET LOCAL ROLE authenticated` means ids resolved *inside* a test transaction
  are themselves subject to RLS. Resolve them as superuser first (`\gset`), or
  the id comes back NULL, the auto-stamp trigger fills in the caller's own org,
  and a cross-tenant test silently becomes a same-tenant no-op.
- Always assert on the *reason* a statement was refused, not just that it was.
  A service-role case "passed" on `invalid input syntax for type json` — the
  `auth.uid()` shim throwing on absent claims — rather than on the policy under
  test.

## Adding a table later

1. `org_id uuid not null references public.organizations(id) on delete cascade`
2. An index on `org_id`, plus a composite one matching how it is queried
3. Four policies (select / insert / update / delete), UPDATE carrying both
   `using` and `with check`
4. `set_org_id_trg` and `guard_org_id_trg` triggers
5. `revoke all … from anon`
6. A cross-tenant read and a cross-tenant write case in the suite

Step 6 is the one that catches the other five being wrong.
