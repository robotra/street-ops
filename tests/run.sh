#!/usr/bin/env bash
# Tests for productization/schema.sql. See README.md in this folder.
#
# Usage:  bash run.sh [path/to/schema.sql]        (default: ../schema.sql)
#
# Connects with the usual libpq variables: PGHOST, PGPORT, PGUSER (must be a superuser),
# PGPASSWORD. PGDATABASE, if set, is only used for admin commands (default "postgres").
# Use a throwaway server: the script creates and drops its own databases and the cluster-wide
# roles street_app and street_ops. It refuses to run if those roles are used by any other
# database on the server.
#
# Three stages, each on a fresh database:
#   1. schema loaded by the superuser, then every NN_*.sql test in this folder, in order
#   2. schema loaded by a non-superuser with CREATEROLE BYPASSRLS (as on a managed database),
#      then the same tests as that role
#   3. concurrency: an owner change racing an uncommitted deployment insert, in two sessions
#
# Set KEEP_DBS=1 to leave the databases and roles in place after a failure, for inspection.
# Exits non-zero on the first failure.

set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
schema=${1:-$here/../schema.sql}
[ -f "$schema" ] || { echo "FAIL: schema not found: $schema" >&2; exit 2; }
schema="$(cd "$(dirname "$schema")" && pwd)/$(basename "$schema")"

admin_db=${PGDATABASE:-postgres}
unset PGDATABASE PGAPPNAME   # every call names its database; race tests set their own app names

prefix=street_schema_test
db_super=${prefix}_super
db_loader=${prefix}_loader
db_race=${prefix}_race
loader=${prefix}_loader      # role name; databases and roles have separate namespaces

PSQL=(psql -X -q -v ON_ERROR_STOP=1)
tmp=$(mktemp -d)
holder_pid=

fail() { echo "FAIL: $*" >&2; exit 1; }
step() { echo; echo "=== $*"; }

# sql <database> <command>: one command, unaligned output without headers.
# Server notices such as "does not exist, skipping" are hidden.
sql() { PGOPTIONS="${PGOPTIONS:-} -c client_min_messages=warning" "${PSQL[@]}" -At -d "$1" -c "$2"; }

drop_dbs() {
    local db
    for db in "$db_super" "$db_loader" "$db_race"; do
        sql "$admin_db" "DROP DATABASE IF EXISTS $db WITH (FORCE)"
    done
}

# street_app and street_ops are shared by every database on the server. Drop them only when
# nothing outside this script's (already dropped) databases depends on them. Role memberships
# (pg_auth_members) are left out: the loader stage grants itself street_app and street_ops,
# and dropping the roles removes those grants.
drop_roles() {
    local used
    used=$(sql "$admin_db" "
        SELECT string_agg(DISTINCT r.rolname || ' (' || coalesce(d.datname, 'a database or tablespace') || ')', ', ')
        FROM pg_shdepend s
        JOIN pg_roles r ON r.oid = s.refobjid
        LEFT JOIN pg_database d ON d.oid = s.dbid
        WHERE s.refclassid = 'pg_authid'::regclass
          AND s.classid <> 'pg_auth_members'::regclass
          AND r.rolname IN ('street_app', 'street_ops', '$loader')")
    if [ -n "$used" ]; then
        echo "FAIL: roles still in use outside the test databases: $used" >&2
        echo "      This script drops street_app and street_ops. Run it against a throwaway server." >&2
        return 1
    fi
    sql "$admin_db" "DROP ROLE IF EXISTS street_app; DROP ROLE IF EXISTS street_ops; DROP ROLE IF EXISTS $loader"
}

cleanup() {
    local status=$?
    set +e
    if [ -n "$holder_pid" ]; then kill "$holder_pid" 2>/dev/null; wait "$holder_pid" 2>/dev/null; fi
    rm -rf "$tmp"
    if [ "$status" -ne 0 ] && [ "${KEEP_DBS:-0}" = 1 ]; then
        echo "KEEP_DBS=1: leaving the test databases and roles in place"
    else
        drop_dbs && drop_roles || { echo "WARNING: cleanup failed" >&2; [ "$status" -ne 0 ] || status=1; }
    fi
    echo
    if [ "$status" -eq 0 ]; then echo "ALL SCHEMA TESTS PASSED"; else echo "SCHEMA TESTS FAILED" >&2; fi
    exit "$status"
}

# ---------------------------------------------------------------- preflight
command -v psql >/dev/null || fail "psql not found on PATH"
for _ in $(seq 1 30); do   # a server that was just started may need a few seconds
    sql "$admin_db" "SELECT 1" >/dev/null 2>&1 && break
    sleep 1
done
sql "$admin_db" "SELECT 1" >/dev/null || fail "can't connect to the server (check PGHOST, PGPORT, PGUSER, PGPASSWORD)"
[ "$(sql "$admin_db" "SELECT rolsuper FROM pg_roles WHERE rolname = current_user")" = t ] \
    || fail "PGUSER must be a superuser: the tests create databases and roles"
[ "$(sql "$admin_db" "SHOW server_version_num")" -ge 160000 ] || fail "schema.sql needs PostgreSQL 16 or later"
echo "Server: $(sql "$admin_db" "SELECT version()")"
echo "Schema: $schema"

# Leftovers from an earlier run that was killed or used KEEP_DBS=1.
drop_dbs
drop_roles || exit 1
trap cleanup EXIT

# run_sql_tests <database> <label> [command prefix ...]: runs NN_*.sql in order on one database.
run_sql_tests() {
    local db=$1 label=$2 f n=0
    shift 2
    for f in "$here"/[0-9][0-9]_*.sql; do
        f=$(basename "$f")
        echo "--- $f"
        (cd "$here" && "$@" "${PSQL[@]}" -d "$db" -f "$f") || fail "$f failed (schema loaded by $label)"
        n=$((n + 1))
    done
    [ "$n" -gt 0 ] || fail "no NN_*.sql tests found in $here"
}

# ---------------------------------------------------------------- 1. superuser
step "1/3 schema loaded by the superuser"
sql "$admin_db" "CREATE DATABASE $db_super"
"${PSQL[@]}" -d "$db_super" -f "$schema" || fail "schema did not load as the superuser"
run_sql_tests "$db_super" superuser
sql "$admin_db" "DROP DATABASE $db_super WITH (FORCE)"
drop_roles || exit 1

# ---------------------------------------------------------------- 2. non-superuser loader
step "2/3 schema loaded by a non-superuser with CREATEROLE BYPASSRLS"
pw=$(sql "$admin_db" "SELECT md5(random()::text || clock_timestamp()::text)")
sql "$admin_db" "CREATE ROLE $loader LOGIN CREATEROLE BYPASSRLS PASSWORD '$pw'"
sql "$admin_db" "CREATE DATABASE $db_loader OWNER $loader"
as_loader=(env PGUSER="$loader" PGPASSWORD="$pw")
"${as_loader[@]}" "${PSQL[@]}" -d "$db_loader" -f "$schema" || fail "schema did not load as $loader"

supers=$(sql "$db_loader" "SELECT string_agg(rolname, ', ') FROM pg_roles
                           WHERE rolname IN ('$loader', 'street_app', 'street_ops') AND rolsuper")
[ -z "$supers" ] || fail "superuser roles after a non-superuser load: $supers"
[ "$(sql "$db_loader" "SELECT count(*) FROM pg_roles WHERE rolname IN ('street_app', 'street_ops')")" = 2 ] \
    || fail "street_app and street_ops were not created"
others=$(sql "$db_loader" "SELECT string_agg(tablename, ', ') FROM pg_tables
                           WHERE schemaname = 'public' AND tableowner <> '$loader'")
[ -z "$others" ] || fail "tables not owned by $loader: $others"
echo "ok: $loader is not a superuser, created street_app and street_ops, and owns every table"

# The tests switch to street_app and street_ops. On PostgreSQL 16+ the creator of a role gets
# ADMIN on it but not membership, so it grants itself membership first.
"${as_loader[@]}" "${PSQL[@]}" -d "$db_loader" -c "GRANT street_app, street_ops TO $loader"
run_sql_tests "$db_loader" "$loader" "${as_loader[@]}"
sql "$admin_db" "DROP DATABASE $db_loader WITH (FORCE)"
drop_roles || exit 1

# ---------------------------------------------------------------- 3. concurrency
# Each case runs two sessions. The first does its write, then waits inside its open
# transaction until the second session is blocked on a lock (or has finished without
# blocking), then commits. That makes the overlap certain instead of depending on sleeps.
# Each case then checks the final rows, whether the second session succeeded or was refused,
# and that it really had to wait for the first (otherwise the case is not testing a race).
step "3/3 concurrent sessions: owner changes against uncommitted deployment inserts"

A=a0000000-0000-0000-0000-000000000001;  B=b0000000-0000-0000-0000-000000000001
UA=aa000000-0000-0000-0000-000000000001; UB=bb000000-0000-0000-0000-000000000001
SA=a5000000-0000-0000-0000-000000000001; U=a1000000-0000-0000-0000-000000000001

# Ends the first session's transaction. RESET ROLE first: pg_stat_activity shows another
# session's wait state only to a privileged role. race_control.second_done is set by this
# script once the second session has returned.
wait_then_commit="
RESET ROLE;
DO \$\$ BEGIN
    FOR i IN 1..1200 LOOP   -- safety limit, 60 s
        PERFORM pg_stat_clear_snapshot();
        PERFORM 1 FROM pg_stat_activity
        WHERE application_name = 'race_second' AND datname = current_database() AND wait_event_type = 'Lock';
        IF FOUND THEN RAISE NOTICE 'race: second session waited'; RETURN; END IF;
        PERFORM 1 FROM race_control WHERE second_done;
        IF FOUND THEN RAISE NOTICE 'race: second session finished without waiting'; RETURN; END IF;
        PERFORM pg_sleep(0.05);
    END LOOP;
    RAISE EXCEPTION 'timed out waiting for the second session';
END \$\$;
COMMIT;"

race_psql() { "${PSQL[@]}" -At -d "$db_race" "$@"; }

fresh_race_db() {
    sql "$admin_db" "DROP DATABASE IF EXISTS $db_race WITH (FORCE)"
    sql "$admin_db" "CREATE DATABASE $db_race"
    "${PSQL[@]}" -d "$db_race" -f "$schema" || fail "schema did not load into $db_race"
    race_psql -c "CREATE TABLE race_control (second_done boolean NOT NULL)"
}

# race <label> <first session SQL> <second session SQL>
# Sets second_rc, second_out and second_waited (yes|no).
race() {
    local label=$1 first=$2 second=$3 hrc ready=
    race_psql -c "DELETE FROM race_control"
    env PGAPPNAME=race_holder "${PSQL[@]}" -At -d "$db_race" <<<"$first" >"$tmp/first.out" 2>&1 &
    holder_pid=$!
    # Start the second session only once the first has done its write and is in its wait loop.
    for _ in $(seq 1 100); do
        if [ "$(race_psql -c "SELECT count(*) FROM pg_stat_activity
                              WHERE application_name = 'race_holder' AND wait_event = 'PgSleep'")" = 1 ]; then
            ready=1; break
        fi
        kill -0 "$holder_pid" 2>/dev/null || break
        sleep 0.1
    done
    if [ -z "$ready" ]; then
        kill "$holder_pid" 2>/dev/null; wait "$holder_pid" 2>/dev/null; holder_pid=
        cat "$tmp/first.out" >&2; fail "$label: the first session did not reach its wait"
    fi
    set +e
    second_out=$(env PGAPPNAME=race_second "${PSQL[@]}" -At -d "$db_race" <<<"$second" 2>&1); second_rc=$?
    race_psql -c "INSERT INTO race_control VALUES (true)"
    wait "$holder_pid"; hrc=$?
    set -e
    holder_pid=
    if [ "$hrc" -ne 0 ]; then cat "$tmp/first.out" >&2; fail "$label: the first session failed"; fi
    if grep -q 'race: second session waited' "$tmp/first.out"; then second_waited=yes; else second_waited=no; fi
    if [ "$second_rc" -eq 0 ]; then
        echo "$label: second session waited=$second_waited, succeeded"
    else
        echo "$label: second session waited=$second_waited, refused: $(echo "$second_out" | grep -o 'ERROR:.*' | head -n 1)"
    fi
}

# check <label> <owner A|B> <open deployments> <total deployments> <second session: ok|refused>
check() {
    local label=$1 got want="$2 $3 $4" bad
    bad=$(race_psql -c "SELECT count(*) FROM deployments d JOIN units u ON u.id = d.unit_id
                        WHERE d.ended_at IS NULL AND u.org_id IS DISTINCT FROM d.org_id")
    [ "$bad" = 0 ] || fail "$label: $bad open deployment(s) on a unit owned by another org"
    got=$(race_psql -c "SELECT (SELECT CASE org_id WHEN '$A' THEN 'A' WHEN '$B' THEN 'B' ELSE 'none' END FROM units)
                        || ' ' || (SELECT count(*) FROM deployments WHERE ended_at IS NULL)
                        || ' ' || (SELECT count(*) FROM deployments)")
    [ "$got" = "$want" ] || fail "$label: owner/open/total is '$got', expected '$want'"
    case $5 in
        ok)      [ "$second_rc" -eq 0 ] || { echo "$second_out" >&2; fail "$label: the second session should have succeeded"; } ;;
        refused) [ "$second_rc" -ne 0 ] || fail "$label: the second session should have been refused" ;;
    esac
    [ "$second_waited" = yes ] || fail "$label: the second session never waited for the first, so the race was not exercised"
    echo "ok: $label (owner $2, $3 open, $4 total, second session $5)"
}

tenant_insert_sql() {
    cat <<SQL
BEGIN;
SET LOCAL ROLE street_app;
SET LOCAL app.org_id = '$A';
INSERT INTO deployments (org_id, site_id, unit_id) VALUES ('$A', '$SA', '$U');
SQL
}

# transfer_sql <lock the unit first: 1|0>: the owner change sequence a staff release runs.
transfer_sql() {
    echo "BEGIN;"
    echo "SET LOCAL ROLE street_ops;"
    [ "$1" = 1 ] && echo "SELECT 1 FROM units WHERE id = '$U' FOR UPDATE;"
    cat <<SQL
UPDATE deployments SET ended_at = now() + interval '1 second' WHERE unit_id = '$U' AND ended_at IS NULL;
UPDATE units SET org_id = '$B' WHERE id = '$U';
SQL
}

reset_race() {
    race_psql >/dev/null <<SQL
DELETE FROM deployments; DELETE FROM sites; DELETE FROM units; DELETE FROM organizations;
INSERT INTO organizations (id, name, slug) VALUES ('$A', 'A', 'a'), ('$B', 'B', 'b');
INSERT INTO sites (id, org_id, name) VALUES ('$SA', '$A', 'A site');
INSERT INTO units (id, serial, particle_device_id, particle_serial, particle_product_id, state, org_id)
VALUES ('$U', 'SO-1', 'dev', 'P1', 1, 'active', '$A');
SQL
}

fresh_race_db

echo "--- race 1: tenant inserts a deployment; an owner change that skips the unit lock runs meanwhile"
reset_race
race "race 1" "$(tenant_insert_sql)$wait_then_commit" "$(transfer_sql 0) COMMIT;"
check "race 1" A 1 1 refused

echo "--- race 2: owner change (unit locked) is uncommitted; tenant inserts a deployment meanwhile"
reset_race
race "race 2" "$(transfer_sql 1)$wait_then_commit" "$(tenant_insert_sql) COMMIT;"
check "race 2" B 0 0 refused

echo "--- race 3: tenant inserts a deployment; the owner change locks the unit and waits, then closes it"
reset_race
race "race 3" "$(tenant_insert_sql)$wait_then_commit" "$(transfer_sql 1) COMMIT;"
check "race 3" B 0 1 ok

echo "--- race 4: transfer completes (claim_complete) while a tenant deployment insert is uncommitted"
fresh_race_db
race_psql >/dev/null <<SQL
INSERT INTO organizations (id, name, slug) VALUES ('$A', 'A', 'a'), ('$B', 'B', 'b');
INSERT INTO users (id, cognito_sub, email) VALUES ('$UA', 'a', 'a@example.invalid'), ('$UB', 'b', 'b@example.invalid');
INSERT INTO memberships (org_id, user_id, role) VALUES ('$A', '$UA', 'admin'), ('$B', '$UB', 'admin');
INSERT INTO sites (id, org_id, name) VALUES ('$SA', '$A', 'A site');
INSERT INTO units (id, serial, particle_device_id, particle_serial, particle_product_id, state, org_id, claim_code)
VALUES ('$U', 'SO-1', 'dev', 'P1', 1, 'active', '$A', 'A1AAAAAAAAA1');
BEGIN; SET LOCAL ROLE street_app; SET LOCAL app.user_id = '$UA'; SET LOCAL app.org_id = '$A';
SELECT transfer_create('$U', sha256('x')); COMMIT;
BEGIN; SET LOCAL ROLE street_app; SET LOCAL app.user_id = '$UB'; SET LOCAL app.org_id = '$B';
SELECT transfer_accept('A1AAAAAAAAA1', sha256('x')); COMMIT;
UPDATE claims SET presence_event_at = clock_timestamp();
SQL
[ "$(race_psql -c "SELECT count(*) FROM claims WHERE status = 'awaiting_presence'")" = 1 ] \
    || fail "race 4: setup did not leave one claim awaiting completion"
race "race 4" "$(tenant_insert_sql)$wait_then_commit" "
BEGIN; SET LOCAL ROLE street_app; SET LOCAL app.user_id = '$UB'; SET LOCAL app.org_id = '$B';
DO \$\$ BEGIN
    IF NOT (SELECT claim_complete(id) FROM claims) THEN RAISE EXCEPTION 'claim_complete returned false'; END IF;
END \$\$;
COMMIT;"
check "race 4" B 0 1 ok

echo
echo "RACE TESTS PASSED"
