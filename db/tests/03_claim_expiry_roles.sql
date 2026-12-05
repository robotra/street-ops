-- Stale-claim expiry and the role checks in claim_complete and end_deployment.
-- Run by run.sh right after 01_smoke.sql and 02_claims_transfers.sql on the same database,
-- as the role that loaded the schema.
\set ON_ERROR_STOP 1
\set QUIET 1
-- orgs A=a0..01 (ua admin) B=b0..01 (ub admin) C=c0..01 (ua member); viewer = sub-new
SELECT id AS viewer FROM users WHERE cognito_sub = 'sub-new' \gset
INSERT INTO memberships (org_id, user_id, role) VALUES
 ('b0000000-0000-0000-0000-000000000001', :'viewer', 'viewer'),
 ('c0000000-0000-0000-0000-000000000001', :'viewer', 'viewer');
INSERT INTO units (id, serial, particle_device_id, particle_serial, particle_product_id, state, claim_code) VALUES
 ('55000000-0000-0000-0000-000000000001', 'SO-ST1', 'dev-st1', 'P-ST1', 1, 'in_stock', 'STXAAAAAAAA1'),
 ('56000000-0000-0000-0000-000000000001', 'SO-ST2', 'dev-st2', 'P-ST2', 1, 'in_stock', 'STXBAAAAAAA1');

-- ================================================================ R1: a passed claim survives a competitor
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'bb000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'b0000000-0000-0000-0000-000000000001', true) \gset
SELECT set_config('test.r1', claim_start('STXAAAAAAAA1')::text, false) \gset
COMMIT;
-- Presence passed inside the window, but B's app hasn't polled and the deadline is gone.
UPDATE claims SET created_at = now() - interval '11 minutes', presence_event_at = now() - interval '5 minutes',
                  presence_deadline = now() - interval '1 minute'
WHERE id = current_setting('test.r1')::uuid;
BEGIN;
SET LOCAL ROLE street_app;   -- org C (ua is a member) tries to take the unit
SELECT set_config('app.user_id', 'aa000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'c0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    IF claim_start('STXAAAAAAAA1') IS NOT NULL THEN RAISE EXCEPTION 'FAIL [r1]: competitor started a claim over a passed one'; END IF;
END $$;
COMMIT;
DO $$ DECLARE n int; BEGIN
    PERFORM 1 FROM claims WHERE id = current_setting('test.r1')::uuid AND status = 'awaiting_presence';
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [r1]: passed claim was expired by a competitor'; END IF;
    SELECT count(*) INTO n FROM claims WHERE unit_id = '55000000-0000-0000-0000-000000000001';
    IF n <> 1 THEN RAISE EXCEPTION 'FAIL [r1]: % claims on the unit', n; END IF;
END $$;
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'bb000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'b0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    IF NOT claim_complete(current_setting('test.r1')::uuid) THEN RAISE EXCEPTION 'FAIL [r1]: passed claim not completed after its deadline'; END IF;
END $$;
COMMIT;
DO $$ BEGIN
    PERFORM 1 FROM units WHERE id = '55000000-0000-0000-0000-000000000001' AND org_id = 'b0000000-0000-0000-0000-000000000001' AND state = 'active';
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [r1]: unit not B''s'; END IF;
    RAISE NOTICE 'ok [r1]: a claim whose presence passed survives a competitor and completes late';
END $$;

-- ================================================================ R2: a failed stale claim still expires
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'bb000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'b0000000-0000-0000-0000-000000000001', true) \gset
SELECT set_config('test.r2', claim_start('STXBAAAAAAA1')::text, false) \gset
COMMIT;
-- Presence arrived, but after the deadline.
UPDATE claims SET created_at = now() - interval '11 minutes', presence_deadline = now() - interval '1 minute',
                  presence_event_at = now() - interval '30 seconds'
WHERE id = current_setting('test.r2')::uuid;
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'aa000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'c0000000-0000-0000-0000-000000000001', true) \gset
SELECT set_config('test.r2c', claim_start('STXBAAAAAAA1')::text, false) \gset
COMMIT;
DO $$ BEGIN
    IF current_setting('test.r2c') = '' THEN RAISE EXCEPTION 'FAIL [r2]: competitor blocked by a failed stale claim'; END IF;
    PERFORM 1 FROM claims WHERE id = current_setting('test.r2')::uuid AND status = 'expired';
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [r2]: failed stale claim not expired'; END IF;
    RAISE NOTICE 'ok [r2]: a stale claim without a timely presence check is expired';
END $$;

-- ================================================================ R3: role checks
INSERT INTO deployments (id, org_id, site_id, unit_id) VALUES
 ('de000000-0000-0000-0000-000000000009', 'b0000000-0000-0000-0000-000000000001',
  'b5000000-0000-0000-0000-000000000001', '55000000-0000-0000-0000-000000000001');
BEGIN;
SET LOCAL ROLE street_app;   -- viewer of B
SELECT set_config('app.user_id', :'viewer', true), set_config('app.org_id', 'b0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    PERFORM end_deployment('de000000-0000-0000-0000-000000000009');
    RAISE EXCEPTION 'FAIL [r3]: viewer ended a deployment';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [r3]: viewer can''t end a deployment';
END $$;
COMMIT;
BEGIN;
SET LOCAL ROLE street_app;   -- API key / embed style session: org but no user
SELECT set_config('app.org_id', 'b0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    PERFORM end_deployment('de000000-0000-0000-0000-000000000009');
    RAISE EXCEPTION 'FAIL [r3]: session without a user ended a deployment';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [r3]: session without a user can''t end a deployment';
END $$;
COMMIT;
DO $$ BEGIN
    PERFORM 1 FROM deployments WHERE id = 'de000000-0000-0000-0000-000000000009' AND ended_at IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [r3]: deployment closed'; END IF;
END $$;
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'bb000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'b0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    IF NOT end_deployment('de000000-0000-0000-0000-000000000009') THEN RAISE EXCEPTION 'FAIL [r3]: admin couldn''t end deployment'; END IF;
    RAISE NOTICE 'ok [r3]: admin can end a deployment';
END $$;
COMMIT;
BEGIN;
SET LOCAL ROLE street_app;   -- viewer of C polls C's claim
SELECT set_config('app.user_id', :'viewer', true), set_config('app.org_id', 'c0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    PERFORM claim_complete(current_setting('test.r2c')::uuid);
    RAISE EXCEPTION 'FAIL [r3]: viewer called claim_complete';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [r3]: viewer can''t complete a claim';
END $$;
COMMIT;
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.org_id', 'c0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    PERFORM claim_complete(current_setting('test.r2c')::uuid);
    RAISE EXCEPTION 'FAIL [r3]: session without a user called claim_complete';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [r3]: session without a user can''t complete a claim';
END $$;
COMMIT;

-- ================================================================ R4: helper privileges
DO $$ BEGIN
    IF has_function_privilege('street_app', 'expire_stale_claims(uuid)', 'EXECUTE')
       OR has_function_privilege('street_ops', 'expire_stale_claims(uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL [r4]: expire_stale_claims callable by an app role';
    END IF;
    RAISE NOTICE 'ok [r4]: expire_stale_claims is internal';
END $$;

\echo CLAIM EXPIRY AND ROLE TESTS PASSED
