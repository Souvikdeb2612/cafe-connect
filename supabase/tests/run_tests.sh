#!/usr/bin/env bash
#
# Tenant isolation test suite.
#
# Spins up a throwaway local Postgres cluster, rebuilds a replica of the
# production schema as it stood before the multi-tenancy work, applies the
# migrations in supabase/migrations, and asserts that one organization cannot
# see or touch another's data.
#
# Requires a local postgres (brew install postgresql@18). Touches nothing
# remote -- safe to run any time.
#
# Usage: ./supabase/tests/run_tests.sh
#
set -euo pipefail

TESTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$TESTS/../.." && pwd)"

# Socket dir must be short: the 103-byte sun_path limit bites inside long
# temp paths.
SOCK="${PGTEST_SOCK:-/tmp/cafe-tenant-test}"
PORT="${PGTEST_PORT:-55432}"
DATA="${PGTEST_DATA:-/tmp/cafe-tenant-test-data}"

for d in /opt/homebrew/opt/postgresql@18/bin /usr/local/opt/postgresql@18/bin; do
  [ -d "$d" ] && export PATH="$d:$PATH"
done
command -v initdb >/dev/null || { echo "postgres not found (brew install postgresql@18)"; exit 1; }

cleanup() {
  if [ "${KEEP_CLUSTER:-0}" != "1" ]; then
    pg_ctl -D "$DATA" stop -m immediate >/dev/null 2>&1 || true
    rm -rf "$DATA" "$SOCK"
  fi
}

if ! pg_ctl -D "$DATA" status >/dev/null 2>&1; then
  rm -rf "$DATA" "$SOCK"; mkdir -p "$SOCK"
  initdb -D "$DATA" -U postgres --auth=trust >/dev/null
  pg_ctl -D "$DATA" -o "-p $PORT -k $SOCK -c listen_addresses=''" -l "$DATA/server.log" start >/dev/null
  trap cleanup EXIT
  for _ in $(seq 1 20); do
    psql -h "$SOCK" -p "$PORT" -U postgres -tc "select 1" >/dev/null 2>&1 && break
    sleep 0.5
  done
fi

PSQL="psql -h $SOCK -p $PORT -U postgres"
$PSQL -q -c "drop database if exists cafetest;" -c "create database cafetest;" postgres
RUN="$PSQL -d cafetest -v ON_ERROR_STOP=1 -q"

echo "== rebuilding pre-migration schema replica"
$RUN -f "$TESTS/00_baseline.sql"
$RUN -f "$TESTS/01_seed_legacy.sql"

# 00_baseline.sql already reflects every migration that had been applied to
# production before this date, capital_additions included. Only the tenancy
# migrations get replayed; re-running the earlier ones would collide.
MIGRATIONS=("$REPO"/supabase/migrations/${MIGRATION_GLOB:-20260820*}.sql)

echo "== applying migrations"
for f in "${MIGRATIONS[@]}"; do
  echo "   $(basename "$f")"
  $RUN -f "$f" 2>&1 | grep -E "ERROR|FATAL" && { echo "migration failed"; exit 1; } || true
done

echo "== applying migrations a second time (idempotency)"
for f in "${MIGRATIONS[@]}"; do
  $RUN -f "$f" >/dev/null 2>&1 || { echo "re-run of $(basename "$f") failed"; exit 1; }
done

echo "== isolation suite"
OUT="$($PSQL -d cafetest -q -f "$TESTS/02_isolation_test.sql" 2>&1)"
echo "$OUT"
if echo "$OUT" | grep -q "^ FAIL"; then
  echo ""
  echo "TENANT ISOLATION FAILURE -- do not deploy"
  exit 1
fi
echo ""
echo "all tenant isolation checks passed"
