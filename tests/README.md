# Schema tests

Tests for [schema.sql](../schema.sql). They run against a real PostgreSQL server (16 or later; CI and the examples use 17). `run.sh` is the only entry point.

## What runs

`run.sh` makes a fresh database for each stage and stops at the first failure with a non-zero exit code.

1. **Superuser load.** Loads `schema.sql` as the connecting superuser, then runs every `NN_*.sql` file in this folder, in order, on that one database.
2. **Non-superuser load.** Creates a login role with only `CREATEROLE BYPASSRLS` (what the schema header asks for, and what a managed database's admin role has), loads `schema.sql` as that role, checks that no role ended up a superuser and that the role owns every table, then runs the same SQL tests as that role.
3. **Concurrency.** Two sessions at once: an owner change (staff release or `claim_complete`) racing a tenant's uncommitted deployment insert. Each case checks that no open deployment ends up on a unit owned by another organization, the exact final rows, and whether the second session should succeed or be refused. The first session holds its transaction open until the second is blocked on a lock, so the overlap doesn't depend on timing. A case fails if the second session never had to wait, since then it isn't testing a race.

| File | Covers |
|---|---|
| `01_smoke.sql` | Unit lifecycle, tenant isolation, resolution functions (API key, embed, user, invitation), street_ops access, new partitions, retention order |
| `02_claims_transfers.sql` | API key prefixes, embed ids, deployment dates, `end_deployment`, claims, transfers, billing portal, org settings, function privileges |
| `03_claim_expiry_roles.sql` | Stale-claim expiry and the role checks in `claim_complete` and `end_deployment` |
| `run.sh` | The runner, and the concurrency cases |

Each SQL check prints `ok [tag]: ...`. A failed check raises an error that starts with `FAIL [tag]`, and `ON_ERROR_STOP` makes psql exit at once. The tag groups the checks for one rule. The SQL files build on each other's rows, so they always run in order on the same database.

## Running it

It needs `bash`, `psql` and a superuser connection, given through the usual `PGHOST`, `PGPORT`, `PGUSER` and `PGPASSWORD` variables.

**Use a throwaway server.** The script creates and drops its own databases (`street_schema_test_*`) and the roles `street_app`, `street_ops` and `street_schema_test_loader`. Roles are shared by every database on a server, so the script refuses to start if `street_app` or `street_ops` is used by any other database. It cleans up after itself, including after a failure, so it can be rerun straight away. Set `KEEP_DBS=1` to leave the databases in place after a failure for inspection; the next run removes them.

An optional argument tests a different schema file: `bash run.sh path/to/other.sql`.

### With psql installed

```sh
docker run -d --name schema-test-pg -p 5432:5432 -e POSTGRES_HOST_AUTH_METHOD=trust postgres:17
PGHOST=localhost PGUSER=postgres bash productization/tests/run.sh
docker rm -f schema-test-pg
```

The script waits up to 30 seconds for a server that has just started.

### Without psql (Windows, Git Bash)

Run the script inside a second `postgres:17` container, which has `psql` and `bash`, on a private Docker network. From the repository root:

```sh
docker network create schema-test
docker run -d --name schema-test-pg --network schema-test -e POSTGRES_HOST_AUTH_METHOD=trust postgres:17
MSYS_NO_PATHCONV=1 docker run --rm --network schema-test \
  -v "$(cygpath -w "$PWD/productization"):/p:ro" \
  -e PGHOST=schema-test-pg -e PGUSER=postgres \
  postgres:17 bash /p/tests/run.sh
docker rm -f schema-test-pg
docker network rm schema-test
```

On Linux or macOS, drop `MSYS_NO_PATHCONV=1` and use `"$PWD/productization"` in place of the `cygpath` call.

### GitHub Actions

A job with a `postgres:17` service container. The Ubuntu runner already has a `psql` client.

```yaml
  schema-tests:
    runs-on: ubuntu-latest
    services:
      postgres:
        image: postgres:17
        env:
          POSTGRES_HOST_AUTH_METHOD: trust
        ports:
          - 5432:5432
        options: >-
          --health-cmd pg_isready --health-interval 5s --health-timeout 5s --health-retries 10
    steps:
      - uses: actions/checkout@v4
      - name: Schema tests
        env:
          PGHOST: localhost
          PGUSER: postgres
        run: bash productization/tests/run.sh
```

## Adding tests

Put new checks in a new `NN_name.sql` file (the next number) or at the end of the file that covers the same area. Use the pattern already in the files: a `DO` block that does the thing and raises `FAIL [tag]: ...` if the result is wrong, or that expects a specific error and raises `FAIL` if no error came. Catch only the error you expect (`insufficient_privilege`, `foreign_key_violation`, ...), so anything else still stops the run. Write tests that pass both when the schema was loaded by the superuser and by the non-superuser role.
