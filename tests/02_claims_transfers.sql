-- API key prefixes, embed ids, deployment dates, end_deployment, claims, transfers, billing
-- portal and org settings, and the privileges of the SECURITY DEFINER functions.
-- Run by run.sh right after 01_smoke.sql on the same database, as the role that loaded the schema.
\set ON_ERROR_STOP 1
\set QUIET 1
-- orgs A=a0..01 (ua admin) B=b0..01 (ub admin) C=c0..01 (ua member); sub-new = A viewer
-- unit a1 owned by A with open deployment de..01; b1 owned by B; stk in stock
SELECT id AS viewer FROM users WHERE cognito_sub = 'sub-new' \gset
UPDATE units SET claim_code = 'A1AAAAAAAAA1' WHERE id = 'a1000000-0000-0000-0000-000000000001';
UPDATE units SET claim_code = 'STKAAAAAAAA1' WHERE id = '51000000-0000-0000-0000-000000000001';
INSERT INTO units (id, serial, particle_device_id, particle_serial, particle_product_id, state, claim_code) VALUES
 ('52000000-0000-0000-0000-000000000001', 'SO-LATE', 'dev-late', 'P-LATE', 1, 'in_stock', 'DEADAAAAAAA1'),
 ('53000000-0000-0000-0000-000000000001', 'SO-SHP',  'dev-shp',  'P-SHP',  1, 'shipped',  'SHPAAAAAAAA1'),
 ('54000000-0000-0000-0000-000000000001', 'SO-SHP2', 'dev-shp2', 'P-SHP2', 1, 'shipped',  'SHPBAAAAAAA1');
INSERT INTO orders (id, number, org_id, customer_name, customer_email, ship_to, quantity, status) VALUES
 ('0d000000-0000-0000-0000-000000000001', 'SO-ORD-1', 'b0000000-0000-0000-0000-000000000001', 'B', 'b@example.invalid', '{}', 2, 'shipped');
INSERT INTO order_units VALUES
 ('0d000000-0000-0000-0000-000000000001', '53000000-0000-0000-0000-000000000001'),
 ('0d000000-0000-0000-0000-000000000001', '54000000-0000-0000-0000-000000000001');

-- ================================================================ api key prefix, embed id
INSERT INTO api_keys (org_id, name, prefix, key_hash) VALUES
 ('a0000000-0000-0000-0000-000000000001', 'k2', 'so_test_', sha256('key-a2'));
\echo ok [f3]: two keys can share a prefix
DO $$ BEGIN
    INSERT INTO embed_tokens (org_id, dashboard_id, public_id) VALUES
     ('a0000000-0000-0000-0000-000000000001', 'ad000000-0000-0000-0000-000000000001', 'short-id');
    RAISE EXCEPTION 'FAIL [f4]: short embed public_id accepted';
EXCEPTION WHEN check_violation THEN RAISE NOTICE 'ok [f4]: embed public_id must be 22+ base64url chars';
END $$;

-- ================================================================ deployment dates
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.org_id', 'a0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    INSERT INTO deployments (org_id, site_id, unit_id, started_at) VALUES
     (current_org(), 'a5000000-0000-0000-0000-000000000001', 'a1000000-0000-0000-0000-000000000001', '2020-01-01');
    RAISE EXCEPTION 'FAIL [f1]: tenant set started_at on insert';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [f1]: tenant can''t set started_at on insert';
END $$;
DO $$ BEGIN
    INSERT INTO deployments (org_id, site_id, unit_id, ended_at) VALUES
     (current_org(), 'a5000000-0000-0000-0000-000000000001', 'a1000000-0000-0000-0000-000000000001', 'infinity');
    RAISE EXCEPTION 'FAIL [f1]: tenant set ended_at on insert';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [f1]: tenant can''t set ended_at on insert';
END $$;
DO $$ BEGIN
    UPDATE deployments SET ended_at = 'infinity' WHERE id = 'de000000-0000-0000-0000-000000000001';
    RAISE EXCEPTION 'FAIL [f1]: tenant updated ended_at';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [f1]: tenant can''t update ended_at';
END $$;
DO $$ BEGIN
    UPDATE deployments SET started_at = '2020-01-01' WHERE id = 'de000000-0000-0000-0000-000000000001';
    RAISE EXCEPTION 'FAIL [f1]: tenant updated started_at';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [f1]: tenant can''t update started_at';
END $$;
DO $$ BEGIN
    UPDATE deployments SET org_id = 'b0000000-0000-0000-0000-000000000001' WHERE id = 'de000000-0000-0000-0000-000000000001';
    RAISE EXCEPTION 'FAIL [f1]: tenant updated org_id';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [f1]: tenant can''t update org_id';
END $$;
DO $$ DECLARE n int; BEGIN
    UPDATE deployments SET beam_angle_deg = 12, mount_height_m = 3, lane_offset_m = 2, invert_direction = true,
                           site_id = 'a5000000-0000-0000-0000-000000000001'
    WHERE id = 'de000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS n = ROW_COUNT;
    IF n <> 1 THEN RAISE EXCEPTION 'FAIL [f1]: descriptive update hit % rows', n; END IF;
    RAISE NOTICE 'ok [f1]: tenant can update the descriptive columns';
END $$;
COMMIT;

-- The owner trigger still covers roles that can write unit_id.
BEGIN;
SET LOCAL ROLE street_ops;
DO $$ BEGIN
    UPDATE deployments SET unit_id = 'b1000000-0000-0000-0000-000000000001' WHERE id = 'de000000-0000-0000-0000-000000000001';
    RAISE EXCEPTION 'FAIL [13]: street_ops moved a deployment to another org''s unit';
EXCEPTION WHEN foreign_key_violation THEN RAISE NOTICE 'ok [13]: trigger refuses moving a deployment to another org''s unit';
END $$;
COMMIT;

-- end_deployment: other org refused; own org works once.
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'bb000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'b0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    IF end_deployment('de000000-0000-0000-0000-000000000001') THEN RAISE EXCEPTION 'FAIL [f1]: org B ended org A''s deployment'; END IF;
    RAISE NOTICE 'ok [f1]: end_deployment refuses another org''s deployment';
END $$;
COMMIT;
DO $$ BEGIN
    PERFORM 1 FROM deployments WHERE id = 'de000000-0000-0000-0000-000000000001' AND ended_at IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [f1]: deployment closed by another org'; END IF;
END $$;
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'aa000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'a0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    IF NOT end_deployment('de000000-0000-0000-0000-000000000001') THEN RAISE EXCEPTION 'FAIL [f1]: own deployment not ended'; END IF;
    IF end_deployment('de000000-0000-0000-0000-000000000001') THEN RAISE EXCEPTION 'FAIL [f1]: ended twice'; END IF;
    PERFORM 1 FROM deployments WHERE id = 'de000000-0000-0000-0000-000000000001' AND ended_at IS NOT NULL AND ended_at <= clock_timestamp();
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [f1]: ended_at not set to the current time'; END IF;
    -- Create and end in one transaction, then open the deployment used by the transfer test.
    INSERT INTO deployments (id, org_id, site_id, unit_id) VALUES
     ('de000000-0000-0000-0000-000000000002', current_org(), 'a5000000-0000-0000-0000-000000000001', 'a1000000-0000-0000-0000-000000000001');
    IF NOT end_deployment('de000000-0000-0000-0000-000000000002') THEN RAISE EXCEPTION 'FAIL [f1]: same-transaction end failed'; END IF;
    INSERT INTO deployments (id, org_id, site_id, unit_id) VALUES
     ('de000000-0000-0000-0000-000000000003', current_org(), 'a5000000-0000-0000-0000-000000000001', 'a1000000-0000-0000-0000-000000000001');
    RAISE NOTICE 'ok [f1]: end_deployment ends own open deployment once (also in the creating transaction)';
END $$;
COMMIT;

-- ================================================================ claims
BEGIN;
SET LOCAL ROLE street_app;   -- public status page: no user, no org
DO $$ BEGIN
    IF claim_code_status('STKAAAAAAAA1') <> 'ready' THEN RAISE EXCEPTION 'FAIL [f2]: stock unit not ready'; END IF;
    IF claim_code_status('stkaaaaaaaa1') <> 'ready' THEN RAISE EXCEPTION 'FAIL [f2]: lowercase code not accepted'; END IF;
    IF claim_code_status('A1AAAAAAAAA1') <> 'owned' THEN RAISE EXCEPTION 'FAIL [f2]: owned unit not reported'; END IF;
    IF claim_code_status('ZZZZZZZZZZZZ') <> 'unknown' THEN RAISE EXCEPTION 'FAIL [f2]: unknown code'; END IF;
    RAISE NOTICE 'ok [f2]: claim_code_status returns status only';
END $$;
DO $$ BEGIN
    PERFORM 1 FROM units WHERE claim_code = 'STKAAAAAAAA1';
    IF FOUND THEN RAISE EXCEPTION 'FAIL [f2]: unowned unit readable by street_app'; END IF;
    INSERT INTO claims (unit_id, org_id, user_id, presence_deadline)
    VALUES ('51000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', now());
    RAISE EXCEPTION 'FAIL [f2]: street_app inserted a claim directly';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [f2]: claims can''t be written directly';
END $$;
COMMIT;

-- Viewer can't claim.
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', :'viewer', true), set_config('app.org_id', 'a0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    PERFORM claim_start('STKAAAAAAAA1');
    RAISE EXCEPTION 'FAIL [f2]: viewer started a claim';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [f2]: viewer can''t claim';
END $$;
COMMIT;

-- B claims the stock unit: waits for presence.
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'bb000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'b0000000-0000-0000-0000-000000000001', true) \gset
SELECT set_config('test.c1', claim_start('STKAAAAAAAA1')::text, false) \gset
DO $$ BEGIN
    IF current_setting('test.c1') = '' THEN RAISE EXCEPTION 'FAIL [f2]: claim not started'; END IF;
    IF claim_complete(current_setting('test.c1')::uuid) THEN RAISE EXCEPTION 'FAIL [f2]: claim completed without presence'; END IF;
    IF claim_start('STKAAAAAAAA1') IS DISTINCT FROM current_setting('test.c1')::uuid THEN RAISE EXCEPTION 'FAIL [f2]: restart didn''t return the open claim'; END IF;
    PERFORM 1 FROM claims WHERE id = current_setting('test.c1')::uuid AND status = 'awaiting_presence';
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [f2]: B can''t poll its claim'; END IF;
    RAISE NOTICE 'ok [f2]: claim waits for the presence check';
END $$;
COMMIT;

-- A can't start a competing claim, see B's claim, or complete it.
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'aa000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'a0000000-0000-0000-0000-000000000001', true) \gset
DO $$ DECLARE n int; BEGIN
    IF claim_start('STKAAAAAAAA1') IS NOT NULL THEN RAISE EXCEPTION 'FAIL [f2]: competing claim started'; END IF;
    SELECT count(*) INTO n FROM claims;
    IF n <> 0 THEN RAISE EXCEPTION 'FAIL [f2]: A sees % claims', n; END IF;
    IF claim_complete(current_setting('test.c1')::uuid) THEN RAISE EXCEPTION 'FAIL [f2]: A completed B''s claim'; END IF;
    IF claim_start('A1AAAAAAAAA1') IS NOT NULL THEN RAISE EXCEPTION 'FAIL [f2]: claim on an owned unit started'; END IF;
    RAISE NOTICE 'ok [f2]: other orgs can''t compete for, see or complete a claim';
END $$;
COMMIT;

-- Presence arrives (ingest worker), then B's poll completes the claim.
BEGIN;
SET LOCAL ROLE street_ops;
UPDATE claims SET presence_event_at = clock_timestamp()
WHERE unit_id = '51000000-0000-0000-0000-000000000001' AND status = 'awaiting_presence';
COMMIT;
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'bb000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'b0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    IF NOT claim_complete(current_setting('test.c1')::uuid) THEN RAISE EXCEPTION 'FAIL [f2]: claim not completed after presence'; END IF;
    PERFORM 1 FROM units WHERE id = '51000000-0000-0000-0000-000000000001' AND state = 'active' AND service_paid_until IS NOT NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [f2]: unit not active for B'; END IF;
    RAISE NOTICE 'ok [f2]: claim completes after the presence check';
END $$;
COMMIT;
DO $$ BEGIN
    PERFORM 1 FROM units WHERE id = '51000000-0000-0000-0000-000000000001' AND org_id = 'b0000000-0000-0000-0000-000000000001';
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [f2]: owner not B'; END IF;
    PERFORM 1 FROM unit_events WHERE unit_id = '51000000-0000-0000-0000-000000000001' AND kind = 'claim';
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [f2]: no claim unit_event'; END IF;
END $$;

-- Presence that arrives after the deadline doesn't count.
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'aa000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'a0000000-0000-0000-0000-000000000001', true) \gset
SELECT set_config('test.c2', claim_start('DEADAAAAAAA1')::text, false) \gset
COMMIT;
BEGIN;
SET LOCAL ROLE street_ops;
UPDATE claims SET presence_deadline = created_at + interval '1 microsecond', presence_event_at = clock_timestamp()
WHERE id = current_setting('test.c2')::uuid;
COMMIT;
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'aa000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'a0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    IF claim_complete(current_setting('test.c2')::uuid) THEN RAISE EXCEPTION 'FAIL [f2]: late presence accepted'; END IF;
    PERFORM 1 FROM claims WHERE id = current_setting('test.c2')::uuid AND status = 'expired';
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [f2]: late claim not expired'; END IF;
    PERFORM 1 FROM units WHERE id = '52000000-0000-0000-0000-000000000001';
    IF FOUND THEN RAISE EXCEPTION 'FAIL [f2]: late claim moved the unit'; END IF;
    RAISE NOTICE 'ok [f2]: presence after the deadline is refused and the claim expires';
END $$;
-- A unit on another org's order still needs presence.
DO $$ DECLARE c uuid; BEGIN
    c := claim_start('SHPBAAAAAAA1');
    IF c IS NULL OR claim_complete(c) THEN RAISE EXCEPTION 'FAIL [f2]: unit on B''s order skipped presence for A'; END IF;
    RAISE NOTICE 'ok [f2]: a unit on another org''s order still needs the presence check';
END $$;
COMMIT;

-- A unit on B's own order completes at once.
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'bb000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'b0000000-0000-0000-0000-000000000001', true) \gset
DO $$ DECLARE c uuid; BEGIN
    c := claim_start('SHPAAAAAAAA1');
    PERFORM 1 FROM claims WHERE id = c AND status = 'complete';
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [f2]: order-linked claim not completed at once'; END IF;
    PERFORM 1 FROM units WHERE id = '53000000-0000-0000-0000-000000000001' AND state = 'active';
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [f2]: order-linked unit not active for B'; END IF;
    RAISE NOTICE 'ok [f2]: a unit on the org''s own order is claimed without presence';
END $$;
COMMIT;

-- ================================================================ transfers
-- A (owner, open deployment de..03 on a1) transfers to B.
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', :'viewer', true), set_config('app.org_id', 'a0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    PERFORM transfer_create('a1000000-0000-0000-0000-000000000001', sha256('xfer'));
    RAISE EXCEPTION 'FAIL [f2]: viewer created a transfer';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [f2]: only admins create transfers';
END $$;
COMMIT;
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'aa000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'a0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    IF transfer_create('b1000000-0000-0000-0000-000000000001', sha256('x')) IS NOT NULL THEN RAISE EXCEPTION 'FAIL [f2]: A transferred B''s unit'; END IF;
    IF transfer_create('a1000000-0000-0000-0000-000000000001', sha256('old')) IS NULL THEN RAISE EXCEPTION 'FAIL [f2]: transfer not created'; END IF;
    IF transfer_create('a1000000-0000-0000-0000-000000000001', sha256('xfer')) IS NULL THEN RAISE EXCEPTION 'FAIL [f2]: second transfer not created'; END IF;
    IF transfer_accept('A1AAAAAAAAA1', sha256('xfer')) IS NOT NULL THEN RAISE EXCEPTION 'FAIL [f2]: seller accepted own transfer'; END IF;
    RAISE NOTICE 'ok [f2]: transfer created by the owner only';
END $$;
COMMIT;
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'bb000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'b0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    IF transfer_accept('A1AAAAAAAAA1', sha256('wrong')) IS NOT NULL THEN RAISE EXCEPTION 'FAIL [f2]: wrong transfer code accepted'; END IF;
    IF transfer_accept('A1AAAAAAAAA1', sha256('old')) IS NOT NULL THEN RAISE EXCEPTION 'FAIL [f2]: replaced transfer code accepted'; END IF;
    PERFORM set_config('test.c3', transfer_accept('A1AAAAAAAAA1', sha256('xfer'))::text, false);
    IF current_setting('test.c3') = '' THEN RAISE EXCEPTION 'FAIL [f2]: transfer not accepted'; END IF;
    IF claim_complete(current_setting('test.c3')::uuid) THEN RAISE EXCEPTION 'FAIL [f2]: transfer completed without presence'; END IF;
    RAISE NOTICE 'ok [f2]: transfer accepted with the right code, still waits for presence';
END $$;
COMMIT;
DO $$ BEGIN
    PERFORM 1 FROM units WHERE id = 'a1000000-0000-0000-0000-000000000001' AND org_id = 'a0000000-0000-0000-0000-000000000001';
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [f2]: unit moved before presence'; END IF;
    PERFORM 1 FROM deployments WHERE id = 'de000000-0000-0000-0000-000000000003' AND ended_at IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [f2]: deployment closed before presence'; END IF;
END $$;
BEGIN;
SET LOCAL ROLE street_ops;
UPDATE claims SET presence_event_at = clock_timestamp() WHERE id = current_setting('test.c3')::uuid;
COMMIT;
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'bb000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'b0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    IF NOT claim_complete(current_setting('test.c3')::uuid) THEN RAISE EXCEPTION 'FAIL [f2]: transfer claim not completed'; END IF;
END $$;
COMMIT;
DO $$ BEGIN
    PERFORM 1 FROM units WHERE id = 'a1000000-0000-0000-0000-000000000001' AND org_id = 'b0000000-0000-0000-0000-000000000001';
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [f2]: unit not moved to B'; END IF;
    PERFORM 1 FROM deployments WHERE unit_id = 'a1000000-0000-0000-0000-000000000001' AND ended_at IS NULL;
    IF FOUND THEN RAISE EXCEPTION 'FAIL [f2]: old deployment still open'; END IF;
    PERFORM 1 FROM transfers WHERE unit_id = 'a1000000-0000-0000-0000-000000000001' AND completed_at IS NOT NULL
                                AND to_org_id = 'b0000000-0000-0000-0000-000000000001';
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [f2]: transfer not completed'; END IF;
    PERFORM 1 FROM unit_events WHERE unit_id = 'a1000000-0000-0000-0000-000000000001' AND kind = 'transfer';
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [f2]: no transfer unit_event'; END IF;
    RAISE NOTICE 'ok [f2]: transfer closes the old open deployment and moves the unit';
END $$;

-- ================================================================ billing portal, org settings
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', 'aa000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'a0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    IF get_stripe_customer_id('a0000000-0000-0000-0000-000000000001') IS DISTINCT FROM 'cus_A' THEN RAISE EXCEPTION 'FAIL [f2]: own customer id'; END IF;
    BEGIN
        PERFORM get_stripe_customer_id('b0000000-0000-0000-0000-000000000001');
        RAISE EXCEPTION 'FAIL [f2]: got another org''s customer id';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    RAISE NOTICE 'ok [f2]: get_stripe_customer_id returns own org, refuses another';
END $$;
DO $$ DECLARE n int; BEGIN
    UPDATE organizations SET name = 'Org A2', timezone = 'America/Chicago', units_of_speed = 'kmh'
    WHERE id = 'a0000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS n = ROW_COUNT;
    IF n <> 1 THEN RAISE EXCEPTION 'FAIL [f2]: own org settings update hit % rows', n; END IF;
    UPDATE organizations SET name = 'hacked' WHERE id = 'b0000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS n = ROW_COUNT;
    IF n <> 0 THEN RAISE EXCEPTION 'FAIL [f2]: updated org B'; END IF;
    UPDATE organizations SET name = 'hacked' WHERE id = 'c0000000-0000-0000-0000-000000000001';   -- visible (member), not current
    GET DIAGNOSTICS n = ROW_COUNT;
    IF n <> 0 THEN RAISE EXCEPTION 'FAIL [f2]: updated org C (not the current org)'; END IF;
    UPDATE organizations SET name = 'hacked';
    GET DIAGNOSTICS n = ROW_COUNT;
    IF n <> 1 THEN RAISE EXCEPTION 'FAIL [f2]: unfiltered update hit % rows', n; END IF;
    RAISE NOTICE 'ok [f2]: org settings update limited to the current org';
END $$;
DO $$ BEGIN
    UPDATE organizations SET stripe_customer_id = 'cus_B' WHERE id = current_org();
    RAISE EXCEPTION 'FAIL [f2]: tenant changed stripe_customer_id';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [f2]: billing columns not writable';
END $$;
DO $$ BEGIN
    UPDATE organizations SET slug = 'x' WHERE id = current_org();
    RAISE EXCEPTION 'FAIL [f2]: tenant changed slug';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [f2]: slug not writable';
END $$;
COMMIT;
BEGIN;
SET LOCAL ROLE street_app;   -- member (not admin) of C asks for C's id
SELECT set_config('app.user_id', 'aa000000-0000-0000-0000-000000000001', true), set_config('app.org_id', 'c0000000-0000-0000-0000-000000000001', true) \gset
DO $$ BEGIN
    PERFORM get_stripe_customer_id('c0000000-0000-0000-0000-000000000001');
    RAISE EXCEPTION 'FAIL [f2]: non-admin got the customer id';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [f2]: get_stripe_customer_id needs an admin';
END $$;
COMMIT;
DO $$ BEGIN
    PERFORM 1 FROM organizations WHERE id = 'b0000000-0000-0000-0000-000000000001' AND name = 'Org B' AND stripe_customer_id = 'cus_B';
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [f2]: org B changed'; END IF;
    PERFORM 1 FROM organizations WHERE id = 'c0000000-0000-0000-0000-000000000001' AND name = 'Org C';
    IF NOT FOUND THEN RAISE EXCEPTION 'FAIL [f2]: org C changed'; END IF;
END $$;

-- ================================================================ function privileges and owner
DO $$ DECLARE f text; BEGIN
    FOREACH f IN ARRAY ARRAY['claim_code_status(text)', 'claim_start(text)', 'claim_complete(uuid)',
                             'transfer_create(uuid, bytea, boolean)', 'transfer_accept(text, bytea)',
                             'end_deployment(uuid)', 'get_stripe_customer_id(uuid)'] LOOP
        IF NOT has_function_privilege('street_app', f, 'EXECUTE') THEN RAISE EXCEPTION 'FAIL: street_app can''t run %', f; END IF;
        IF has_function_privilege('street_ops', f, 'EXECUTE') THEN RAISE EXCEPTION 'FAIL: % open to PUBLIC', f; END IF;
        IF (SELECT proowner FROM pg_proc WHERE oid = f::regprocedure) IN ('street_app'::regrole, 'street_ops'::regrole) THEN
            RAISE EXCEPTION 'FAIL: % owned by an app role', f;
        END IF;
        IF NOT (SELECT prosecdef AND proconfig::text LIKE '%search_path%' FROM pg_proc WHERE oid = f::regprocedure) THEN
            RAISE EXCEPTION 'FAIL: % not SECURITY DEFINER with search_path', f;
        END IF;
    END LOOP;
    IF has_function_privilege('street_app', 'app_user_role(uuid)', 'EXECUTE') THEN RAISE EXCEPTION 'FAIL: app_user_role callable'; END IF;
    RAISE NOTICE 'ok [f2]: new functions are definer, pinned, street_app only';
END $$;

\echo CLAIMS AND TRANSFERS TESTS PASSED
