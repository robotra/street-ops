-- Smoke test for productization/schema.sql: lifecycle checks, tenant isolation, resolution
-- functions, street_ops access, partitions and retention.
-- Run by run.sh against a database where the schema was just loaded, as the role that loaded it.
-- 02 and 03 run after this file on the same database and reuse the rows it creates.
-- The tag in each message ([13], [f2] ...) groups the checks for one rule.
\set ON_ERROR_STOP 1
\set QUIET 1

-- Fixed ids:
--   orgs  A=a0..01  B=b0..01  C=c0..01
--   users ua=aa..01 (A admin, C member)  ub=bb..01 (B)
--   sites sa=a5..01 (A)  sb=b5..01 (B)
--   units ua1=a1..01 (A, active)  ub1=b1..01 (B, active)  stk=51..01 (in stock, no org)
INSERT INTO organizations (id, name, slug, billing_email, stripe_customer_id) VALUES
 ('a0000000-0000-0000-0000-000000000001', 'Org A', 'org-a', 'a@example.invalid', 'cus_A'),
 ('b0000000-0000-0000-0000-000000000001', 'Org B', 'org-b', 'b@example.invalid', 'cus_B'),
 ('c0000000-0000-0000-0000-000000000001', 'Org C', 'org-c', NULL, NULL);
INSERT INTO users (id, cognito_sub, email) VALUES
 ('aa000000-0000-0000-0000-000000000001', 'sub-a', 'ua@example.invalid'),
 ('bb000000-0000-0000-0000-000000000001', 'sub-b', 'ub@example.invalid');
INSERT INTO memberships (org_id, user_id, role) VALUES
 ('a0000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'admin'),
 ('c0000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'member'),
 ('b0000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'admin');
INSERT INTO sites (id, org_id, name) VALUES
 ('a5000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001', 'A site'),
 ('b5000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000001', 'B site');

-- [17] receiving import: no serial yet.
INSERT INTO units (id, particle_device_id, particle_serial, particle_product_id) VALUES
 ('a1000000-0000-0000-0000-000000000001', 'dev-a', 'P-A', 1),
 ('b1000000-0000-0000-0000-000000000001', 'dev-b', 'P-B', 1),
 ('51000000-0000-0000-0000-000000000001', 'dev-s', 'P-S', 1);
UPDATE units SET state = 'assembled';
UPDATE units SET state = 'tested';
DO $$ BEGIN
    UPDATE units SET state = 'labeled' WHERE id = 'a1000000-0000-0000-0000-000000000001';
    RAISE EXCEPTION 'FAIL [17]: labeled without a serial was accepted';
EXCEPTION WHEN check_violation THEN RAISE NOTICE 'ok [17]: labeled requires a serial';
END $$;
UPDATE units SET serial = 'SO-' || particle_serial, state = 'labeled';
UPDATE units SET state = 'active', org_id = 'a0000000-0000-0000-0000-000000000001' WHERE id = 'a1000000-0000-0000-0000-000000000001';
UPDATE units SET state = 'active', org_id = 'b0000000-0000-0000-0000-000000000001' WHERE id = 'b1000000-0000-0000-0000-000000000001';
UPDATE units SET state = 'in_stock' WHERE id = '51000000-0000-0000-0000-000000000001';
DO $$ BEGIN
    INSERT INTO units (particle_device_id, particle_serial, particle_product_id, state) VALUES ('dev-x', 'P-X', 1, 'retired');
    RAISE NOTICE 'ok [17]: a scrapped unit may be retired without a serial';
END $$;

INSERT INTO dashboards (id, org_id, name) VALUES
 ('bd000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000001', 'B dash'),
 ('ad000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001', 'A dash');
INSERT INTO api_keys (org_id, name, prefix, key_hash) VALUES
 ('a0000000-0000-0000-0000-000000000001', 'k', 'so_test_', sha256('key-a'));
INSERT INTO embed_tokens (org_id, dashboard_id, public_id) VALUES
 ('a0000000-0000-0000-0000-000000000001', 'ad000000-0000-0000-0000-000000000001', 'embA_0000000000000000000000');
INSERT INTO embed_tokens (org_id, dashboard_id, public_id, revoked_at) VALUES
 ('a0000000-0000-0000-0000-000000000001', 'ad000000-0000-0000-0000-000000000001', 'embRevoked0000000000000000', now());
INSERT INTO invitations (org_id, email, role, token_hash, expires_at) VALUES
 ('a0000000-0000-0000-0000-000000000001', 'new@example.invalid', 'viewer', sha256('invite-1'), now() + interval '7 days');
INSERT INTO plans (code, name, price_per_unit_month, stripe_price_id) VALUES ('standard', 'Standard', 20, 'price_x');
INSERT INTO subscriptions (org_id, plan_code) VALUES ('a0000000-0000-0000-0000-000000000001', 'standard');

-- ---------------------------------------------------------------- street_app as org A
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.org_id', 'a0000000-0000-0000-0000-000000000001', true) \gset

DO $$ BEGIN
    INSERT INTO deployments (org_id, site_id, unit_id) VALUES
     (current_org(), 'a5000000-0000-0000-0000-000000000001', 'b1000000-0000-0000-0000-000000000001');
    RAISE EXCEPTION 'FAIL [13]: deployment on another org''s unit accepted';
EXCEPTION WHEN foreign_key_violation THEN RAISE NOTICE 'ok [13]: deployment on another org''s unit refused';
END $$;
DO $$ BEGIN
    INSERT INTO deployments (org_id, site_id, unit_id) VALUES
     (current_org(), 'b5000000-0000-0000-0000-000000000001', 'a1000000-0000-0000-0000-000000000001');
    RAISE EXCEPTION 'FAIL [13]: deployment at another org''s site accepted';
EXCEPTION WHEN foreign_key_violation THEN RAISE NOTICE 'ok [13]: deployment at another org''s site refused';
END $$;
DO $$ BEGIN
    INSERT INTO deployments (org_id, site_id, unit_id) VALUES
     (current_org(), 'a5000000-0000-0000-0000-000000000001', '51000000-0000-0000-0000-000000000001');
    RAISE EXCEPTION 'FAIL [13]: deployment on an unowned in-stock unit accepted';
EXCEPTION WHEN foreign_key_violation THEN RAISE NOTICE 'ok [13]: deployment on an in-stock unit refused';
END $$;
INSERT INTO deployments (id, org_id, site_id, unit_id) VALUES
 ('de000000-0000-0000-0000-000000000001', current_org(), 'a5000000-0000-0000-0000-000000000001', 'a1000000-0000-0000-0000-000000000001');
DO $$ BEGIN
    UPDATE deployments SET unit_id = 'b1000000-0000-0000-0000-000000000001' WHERE id = 'de000000-0000-0000-0000-000000000001';
    RAISE EXCEPTION 'FAIL [13]: moving a deployment to another org''s unit accepted';
EXCEPTION WHEN foreign_key_violation OR insufficient_privilege THEN RAISE NOTICE 'ok [13]: moving a deployment to another org''s unit refused';
END $$;
DO $$ BEGIN
    INSERT INTO embed_tokens (org_id, dashboard_id, public_id) VALUES
     (current_org(), 'bd000000-0000-0000-0000-000000000001', 'embSteal000000000000000000');
    RAISE EXCEPTION 'FAIL [13]: embed token on another org''s dashboard accepted';
EXCEPTION WHEN foreign_key_violation THEN RAISE NOTICE 'ok [13]: embed token on another org''s dashboard refused';
END $$;

-- [15] organizations
DO $$ DECLARE n int; BEGIN
    SELECT count(*) INTO n FROM organizations;
    IF n <> 1 THEN RAISE EXCEPTION 'FAIL [15]: tenant sees % organizations', n; END IF;
    PERFORM 1 FROM organizations WHERE id = 'b0000000-0000-0000-0000-000000000001';
    IF FOUND THEN RAISE EXCEPTION 'FAIL [15]: tenant sees org B'; END IF;
    RAISE NOTICE 'ok [15]: tenant sees only its own organization';
END $$;
DO $$ BEGIN
    PERFORM billing_email FROM organizations;
    RAISE EXCEPTION 'FAIL [15]: billing_email readable by street_app';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [15]: billing_email not granted to street_app';
END $$;

-- lows[7] and survey data are read-only for the tenant
DO $$ BEGIN
    UPDATE subscriptions SET plan_code = 'standard';
    RAISE EXCEPTION 'FAIL [lows7]: street_app can update subscriptions';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [lows7]: subscriptions read-only for street_app';
END $$;
DO $$ BEGIN
    DELETE FROM billing_periods;
    RAISE EXCEPTION 'FAIL [lows7]: street_app can delete billing_periods';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [lows7]: billing_periods read-only for street_app';
END $$;
DO $$ DECLARE n int; BEGIN
    SELECT count(*) INTO n FROM subscriptions;
    IF n <> 1 THEN RAISE EXCEPTION 'FAIL [lows7]: tenant sees % subscriptions', n; END IF;
    RAISE NOTICE 'ok [lows7]: tenant can read its subscription';
END $$;
DO $$ BEGIN
    INSERT INTO reports (unit_id, published_at, org_id, start_at, listen_s, clock_set, mode, in_n, out_n)
    VALUES ('b1000000-0000-0000-0000-000000000001', '2026-12-10', current_org(), '2026-12-10', 60, true, 'normal', 0, 0);
    RAISE EXCEPTION 'FAIL [13]: street_app can insert reports';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok [13]: reports read-only for street_app';
END $$;
COMMIT;

-- ---------------------------------------------------------------- [14] resolution
BEGIN;
SET LOCAL ROLE street_app;
-- No app.org_id, no app.user_id yet.
DO $$ DECLARE r record; n int; BEGIN
    SELECT * INTO r FROM resolve_api_key('so_test_', sha256('key-a'));
    IF r.org_id IS DISTINCT FROM 'a0000000-0000-0000-0000-000000000001' THEN RAISE EXCEPTION 'FAIL [14]: api key not resolved'; END IF;
    SELECT count(*) INTO n FROM resolve_api_key('so_test_', sha256('wrong'));
    IF n <> 0 THEN RAISE EXCEPTION 'FAIL [14]: wrong key resolved'; END IF;
    SELECT * INTO r FROM resolve_embed('embA_0000000000000000000000');
    IF r.org_id IS DISTINCT FROM 'a0000000-0000-0000-0000-000000000001' THEN RAISE EXCEPTION 'FAIL [14]: embed not resolved'; END IF;
    SELECT count(*) INTO n FROM resolve_embed('embRevoked0000000000000000');
    IF n <> 0 THEN RAISE EXCEPTION 'FAIL [14]: revoked embed resolved'; END IF;
    IF resolve_user('sub-a', 'ua@example.invalid') IS DISTINCT FROM 'aa000000-0000-0000-0000-000000000001' THEN
        RAISE EXCEPTION 'FAIL [14]: existing user not resolved';
    END IF;
    RAISE NOTICE 'ok [14]: api key, embed and user resolve before app.org_id is set';
END $$;
SELECT set_config('app.user_id', 'aa000000-0000-0000-0000-000000000001', true) \gset
DO $$ DECLARE n int; BEGIN
    SELECT count(*) INTO n FROM memberships;
    IF n <> 2 THEN RAISE EXCEPTION 'FAIL [14]: user sees % memberships, expected 2', n; END IF;
    PERFORM 1 FROM memberships WHERE user_id <> current_app_user();
    IF FOUND THEN RAISE EXCEPTION 'FAIL [14]: user sees other users'' memberships'; END IF;
    SELECT count(*) INTO n FROM organizations;
    IF n <> 2 THEN RAISE EXCEPTION 'FAIL [15]: org picker shows % orgs, expected 2', n; END IF;
    PERFORM 1 FROM organizations WHERE id = 'b0000000-0000-0000-0000-000000000001';
    IF FOUND THEN RAISE EXCEPTION 'FAIL [15]: org picker shows org B'; END IF;
    SELECT count(*) INTO n FROM users;
    IF n <> 1 THEN RAISE EXCEPTION 'FAIL [14]: user sees % users before org is set', n; END IF;
    RAISE NOTICE 'ok [14]: user resolves its own memberships; org picker shows A and C only';
END $$;
SELECT set_config('app.org_id', 'a0000000-0000-0000-0000-000000000001', true) \gset
DO $$ DECLARE n int; BEGIN
    PERFORM 1 FROM users WHERE id = 'bb000000-0000-0000-0000-000000000001';
    IF FOUND THEN RAISE EXCEPTION 'FAIL [14]: user of org B visible'; END IF;
    RAISE NOTICE 'ok [14]: users of other orgs hidden';
END $$;
COMMIT;

-- Invitation acceptance by a first-time user.
BEGIN;
SET LOCAL ROLE street_app;
SELECT set_config('app.user_id', resolve_user('sub-new', 'new@example.invalid', 'New')::text, true) \gset
DO $$ DECLARE o uuid; n int; BEGIN
    o := accept_invitation(sha256('invite-1'));
    IF o IS DISTINCT FROM 'a0000000-0000-0000-0000-000000000001' THEN RAISE EXCEPTION 'FAIL [14]: invitation not accepted'; END IF;
    IF accept_invitation(sha256('invite-1')) IS NOT NULL THEN RAISE EXCEPTION 'FAIL [14]: invitation accepted twice'; END IF;
    SELECT count(*) INTO n FROM memberships WHERE role = 'viewer';
    IF n <> 1 THEN RAISE EXCEPTION 'FAIL [14]: new membership not visible to the user'; END IF;
    RAISE NOTICE 'ok [14]: invitation accepted once, membership created';
END $$;
COMMIT;

DO $$ BEGIN
    SET LOCAL ROLE street_app;
    PERFORM * FROM api_keys WHERE prefix = 'so_test_';
    IF FOUND THEN RAISE EXCEPTION 'FAIL [14]: api_keys readable without app.org_id'; END IF;
    RAISE NOTICE 'ok [14]: api_keys table still hidden without app.org_id';
END $$;
RESET ROLE;

-- ---------------------------------------------------------------- [12] street_ops
BEGIN;
SET LOCAL ROLE street_ops;
INSERT INTO reports (unit_id, published_at, org_id, deployment_id, site_id, start_at, listen_s, clock_set, mode, in_n, out_n, has_vehicles)
VALUES ('a1000000-0000-0000-0000-000000000001', '2026-12-10 12:00Z', 'a0000000-0000-0000-0000-000000000001',
        'de000000-0000-0000-0000-000000000001', 'a5000000-0000-0000-0000-000000000001', '2026-12-10 11:45Z', 900, true, 'normal', 1, 0, true);
INSERT INTO vehicles (unit_id, published_at, seq, org_id, site_id, seen_at, mph_raw, mph, direction)
VALUES ('a1000000-0000-0000-0000-000000000001', '2026-12-10 12:00Z', 0, 'a0000000-0000-0000-0000-000000000001',
        'a5000000-0000-0000-0000-000000000001', '2026-12-10 11:50Z', 31, 31, 'in');
INSERT INTO unit_events (unit_id, kind, actor) VALUES ('a1000000-0000-0000-0000-000000000001', 'note', 'system:smoke');
DO $$ DECLARE n int; BEGIN
    SELECT count(*) INTO n FROM reports;
    IF n <> 1 THEN RAISE EXCEPTION 'FAIL [12]: street_ops sees % reports', n; END IF;
    SELECT count(*) INTO n FROM units;
    IF n <> 4 THEN RAISE EXCEPTION 'FAIL [12]: street_ops sees % units', n; END IF;
    RAISE NOTICE 'ok [12]: street_ops reads and writes reports, vehicles, units, unit_events';
END $$;
DO $$ BEGIN
    INSERT INTO reports (unit_id, published_at, org_id, deployment_id, start_at, listen_s, clock_set, mode, in_n, out_n)
    VALUES ('a1000000-0000-0000-0000-000000000001', '2026-12-10 12:15Z', 'b0000000-0000-0000-0000-000000000001',
            'de000000-0000-0000-0000-000000000001', '2026-12-10 12:00Z', 900, true, 'normal', 0, 0);
    RAISE EXCEPTION 'FAIL [13]: report with mismatched deployment org accepted';
EXCEPTION WHEN foreign_key_violation THEN RAISE NOTICE 'ok [13]: report deployment must match its org';
END $$;
COMMIT;

-- The monthly job (table owner) adds a partition; street_ops can use it directly.
CREATE TABLE reports_2027_02  PARTITION OF reports  FOR VALUES FROM ('2027-02-01') TO ('2027-03-01');
CREATE TABLE vehicles_2027_02 PARTITION OF vehicles FOR VALUES FROM ('2027-02-01') TO ('2027-03-01');
BEGIN;
SET LOCAL ROLE street_ops;
INSERT INTO reports (unit_id, published_at, org_id, start_at, listen_s, clock_set, mode, in_n, out_n)
VALUES ('a1000000-0000-0000-0000-000000000001', '2027-02-02 00:00Z', NULL, '2027-02-01 23:45Z', 900, true, 'normal', 0, 0);
INSERT INTO reports_2027_02 (unit_id, published_at, start_at, listen_s, clock_set, mode, in_n, out_n)
VALUES ('a1000000-0000-0000-0000-000000000001', '2027-02-03 00:00Z', '2027-02-02 23:45Z', 900, true, 'normal', 0, 0);
DO $$ DECLARE n int; BEGIN
    SELECT count(*) INTO n FROM reports_2027_02;
    IF n <> 2 THEN RAISE EXCEPTION 'FAIL [12]: new partition has % rows', n; END IF;
    RAISE NOTICE 'ok [12]: street_ops can insert/select in a partition created after the schema';
END $$;
COMMIT;

-- ---------------------------------------------------------------- [16] retention, as the table owner
DO $$ BEGIN
    EXECUTE 'DROP TABLE reports_2026_12';
    RAISE EXCEPTION 'FAIL [16]: plain drop of a reports partition succeeded';
EXCEPTION WHEN dependent_objects_still_exist THEN RAISE NOTICE 'ok [16]: plain DROP of reports partition refused';
END $$;
DO $$ BEGIN
    EXECUTE 'ALTER TABLE reports DETACH PARTITION reports_2026_12';
    RAISE EXCEPTION 'FAIL [16]: detach with vehicle rows still present succeeded';
EXCEPTION WHEN foreign_key_violation THEN RAISE NOTICE 'ok [16]: DETACH refused while vehicles rows remain';
END $$;
DROP TABLE raw_events_2026_12;
DROP TABLE vehicles_2026_12;
ALTER TABLE reports DETACH PARTITION reports_2026_12;
DROP TABLE reports_2026_12;
DO $$ DECLARE n int; BEGIN
    SELECT count(*) INTO n FROM pg_constraint
    WHERE contype = 'f' AND conrelid = 'vehicles'::regclass AND confrelid = 'reports'::regclass;
    IF n <> 1 THEN RAISE EXCEPTION 'FAIL [16]: vehicles -> reports FK missing after retention'; END IF;
    SELECT count(*) INTO n FROM pg_constraint
    WHERE contype = 'f' AND conrelid = 'vehicles_2027_01'::regclass;
    IF n < 1 THEN RAISE EXCEPTION 'FAIL [16]: vehicles_2027_01 lost its FK'; END IF;
    RAISE NOTICE 'ok [16]: retention sequence works and the vehicles -> reports FK remains';
END $$;

-- ---------------------------------------------------------------- user resolution and owner changes
-- resolve_user: email already linked to another Cognito subject -> NULL, not an error.
BEGIN;
SET LOCAL ROLE street_app;
DO $$ BEGIN
    IF resolve_user('sub-a-recreated', 'ua@example.invalid') IS NOT NULL THEN
        RAISE EXCEPTION 'FAIL [low]: resolve_user relinked or created a user on a taken email';
    END IF;
    IF resolve_user('sub-a', 'ua@example.invalid') IS DISTINCT FROM 'aa000000-0000-0000-0000-000000000001' THEN
        RAISE EXCEPTION 'FAIL [low]: existing user no longer resolves';
    END IF;
    RAISE NOTICE 'ok [low]: resolve_user returns NULL when the email belongs to another subject';
END $$;
COMMIT;

-- Owner change refused while the unit has an open deployment; allowed once it is closed.
BEGIN;
SET LOCAL ROLE street_ops;
DO $$ BEGIN
    UPDATE units SET org_id = 'b0000000-0000-0000-0000-000000000001' WHERE id = 'a1000000-0000-0000-0000-000000000001';
    RAISE EXCEPTION 'FAIL [13b]: owner changed with an open deployment';
EXCEPTION WHEN foreign_key_violation THEN RAISE NOTICE 'ok [13b]: owner change refused while a deployment is open';
END $$;
SELECT 1 AS unit_locked FROM units WHERE id = 'a1000000-0000-0000-0000-000000000001' FOR UPDATE \gset
UPDATE deployments SET ended_at = now() + interval '1 second' WHERE unit_id = 'a1000000-0000-0000-0000-000000000001' AND ended_at IS NULL;
UPDATE units SET org_id = 'b0000000-0000-0000-0000-000000000001' WHERE id = 'a1000000-0000-0000-0000-000000000001';
\echo ok [13b]: owner change works after the open deployment is closed
ROLLBACK;

-- Resolution functions are owned by the loading role, not street_ops.
DO $$ DECLARE n int; BEGIN
    SELECT count(*) INTO n FROM pg_proc
    WHERE proname IN ('resolve_user', 'resolve_api_key', 'resolve_embed', 'accept_invitation')
      AND proowner = 'street_ops'::regrole;
    IF n <> 0 THEN RAISE EXCEPTION 'FAIL [owner]: % resolution functions owned by street_ops', n; END IF;
    RAISE NOTICE 'ok [owner]: resolution functions owned by the loading role';
END $$;

\echo SMOKE TEST PASSED
