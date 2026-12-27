#!/usr/bin/env bash
# Database test: applies every migration twice to a throwaway PostgreSQL
# container, runs supabase/tests/*.test.sql, compares the seeded rules with
# frontend/src/rules/rulesData.js, and compares the points calculation with
# points_fixtures.json and frontend/src/points/points.js.
# Needs Docker and Node (no npm packages).
# Usage: bash supabase/tests/run.sh
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

IMAGE=postgres:17
WAIT_SECONDS=60
container="actitracker-db-test-$$"

cleanup() { docker rm --force --volumes "$container" >/dev/null 2>&1 || true; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Reads SQL from stdin and stops at the first error.
run_sql() {
  docker exec -i "$container" \
    psql -X -q -v ON_ERROR_STOP=1 -h 127.0.0.1 -U postgres -d postgres "$@"
}

start_server() {
  # No published port and no mounts, so "trust" is reachable only from inside.
  docker run --detach --name "$container" \
    --env POSTGRES_HOST_AUTH_METHOD=trust "$IMAGE" >/dev/null

  # The image first starts a temporary server that listens only on a socket.
  # Asking over TCP waits for the real one.
  local i
  for ((i = 0; i < WAIT_SECONDS; i++)); do
    if docker exec "$container" pg_isready -q -h 127.0.0.1 -U postgres; then
      return 0
    fi
    sleep 1
  done
  echo "PostgreSQL was not ready after ${WAIT_SECONDS}s. Container log:" >&2
  docker logs "$container" >&2
  return 1
}

apply_migrations() {
  local file
  for file in "${migrations[@]}"; do
    echo "  $file"
    { echo "set client_min_messages = warning;"; cat "$file"; } | run_sql
  done
}

run_suite() {
  local auto_grants=$1 file
  echo
  echo "=== Automatic grants: $auto_grants ==="
  start_server
  run_sql -v auto_grants="$auto_grants" < tests/standin.sql

  echo "Migrations, first time:"
  apply_migrations
  echo "Migrations, second time:"
  apply_migrations

  for file in "${tests[@]}"; do
    echo "Test: $file"
    run_sql < "$file" 2>&1
  done

  echo "Compare: seeded rules with rulesData.js"
  run_sql -A -t < tests/rules_dump.sql | node tests/compare_rules.mjs

  echo "Compare: points in SQL with the fixtures and with points.js"
  node tests/compare_points.mjs sql | run_sql -A -t | node tests/compare_points.mjs check
  cleanup
}

shopt -s nullglob
migrations=(migrations/*.sql)
tests=(tests/*.test.sql)
if ((${#migrations[@]} == 0 || ${#tests[@]} == 0)); then
  echo "No migrations or no tests found." >&2
  exit 1
fi

if ! command -v node >/dev/null; then
  echo "Node is needed to compare the rules and the points." >&2
  exit 1
fi

run_suite off   # newer Supabase projects
run_suite on    # older Supabase projects

echo
echo "All database tests passed."
