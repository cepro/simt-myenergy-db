BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap SCHEMA extensions;

SET search_path TO myenergy, extensions, public;

SELECT plan(16);

SELECT is((SELECT current_role), 'tsdbadmin', 'initial role');

--
-- 0034: myenergy.sync_flows_monthly_usage_for(month) syncs one month of
-- flows.circuit_interval_monthly into myenergy.monthly_usage, whether or not
-- that month was synced before (the incremental sync skips it).
--
-- flows.circuit_interval_monthly is a continuous aggregate, which can't be
-- refreshed inside this test's transaction. So it is renamed out of the way
-- and replaced by a plain table with the same columns; the ROLLBACK at the
-- end restores it.
--
-- The session runs in America/Los_Angeles on purpose: flows buckets months at
-- UTC midnight, which is the previous day there, so a sync that depended on
-- the caller's time zone would miss or misdate the month.
--

SET TimeZone = 'America/Los_Angeles';

ALTER MATERIALIZED VIEW flows.circuit_interval_monthly RENAME TO circuit_interval_monthly_0034_real;

CREATE TABLE flows.circuit_interval_monthly (
    circuit_id uuid,
    month timestamptz,
    kwh numeric
);

-- Fixture circuits (A, B, C). Months far in the future so seed data can't
-- collide with them.
INSERT INTO myenergy.circuits (id, type, name, created_at) VALUES
    ('d290f1ee-6c54-4b01-9d0f-003400000001', 'power', '0034 test A', now()),
    ('d290f1ee-6c54-4b01-9d0f-003400000002', 'power', '0034 test B', now()),
    ('d290f1ee-6c54-4b01-9d0f-003400000003', 'power', '0034 test C', now());

INSERT INTO flows.circuit_interval_monthly (circuit_id, month, kwh) VALUES
    ('d290f1ee-6c54-4b01-9d0f-003400000001', '2035-10-01 00:00:00+00', 10.5),
    ('d290f1ee-6c54-4b01-9d0f-003400000002', '2035-10-01 00:00:00+00', 20.25),
    ('d290f1ee-6c54-4b01-9d0f-003400000001', '2035-11-01 00:00:00+00', 11),
    ('d290f1ee-6c54-4b01-9d0f-003400000002', '2035-11-01 00:00:00+00', 21);

PREPARE usage_for(date) AS
    SELECT circuit_id, kwh FROM myenergy.monthly_usage
    WHERE month = $1 AND circuit_id::text LIKE 'd290f1ee-6c54-4b01-9d0f-0034%'
    ORDER BY circuit_id;

PREPARE flows_for(date) AS
    SELECT circuit_id, kwh FROM flows.circuit_interval_monthly
    WHERE month = ($1::timestamp AT TIME ZONE 'UTC')
    ORDER BY circuit_id;

--
-- Access: owner only.
--

SELECT ok(
    NOT has_function_privilege('anon', 'myenergy.sync_flows_monthly_usage_for(date)', 'EXECUTE'),
    'anon cannot execute sync_flows_monthly_usage_for'
);

SELECT ok(
    NOT has_function_privilege('authenticated', 'myenergy.sync_flows_monthly_usage_for(date)', 'EXECUTE'),
    'authenticated cannot execute sync_flows_monthly_usage_for'
);

--
-- The later month is synced first.
--

SELECT results_eq(
    $$ SELECT * FROM myenergy.sync_flows_monthly_usage_for('2035-11-01') $$,
    $$ VALUES (2, 2, 0) $$,
    'later month first: 2 synced, 2 changed, 0 orphaned'
);

-- The problem this migration fixes: the incremental sync now skips October.
SELECT myenergy.sync_flows_to_public_monthly_usage();

SELECT is_empty(
    $$ EXECUTE usage_for('2035-10-01') $$,
    'incremental sync skips the earlier month once a later one is synced'
);

--
-- The earlier month is synced afterwards.
--

SELECT results_eq(
    $$ SELECT * FROM myenergy.sync_flows_monthly_usage_for('2035-10-01') $$,
    $$ VALUES (2, 2, 0) $$,
    'earlier month after a later one: 2 synced, 2 changed, 0 orphaned'
);

SELECT results_eq(
    $$ EXECUTE usage_for('2035-10-01') $$,
    $$ EXECUTE flows_for('2035-10-01') $$,
    'earlier month usage matches flows, dated the first of the month'
);

--
-- A re-import corrects A's October and adds circuit C to October.
--

UPDATE flows.circuit_interval_monthly SET kwh = 15.75
WHERE circuit_id = 'd290f1ee-6c54-4b01-9d0f-003400000001'
  AND month = '2035-10-01 00:00:00+00';

INSERT INTO flows.circuit_interval_monthly (circuit_id, month, kwh) VALUES
    ('d290f1ee-6c54-4b01-9d0f-003400000003', '2035-10-01 00:00:00+00', 5);

SELECT results_eq(
    $$ SELECT * FROM myenergy.sync_flows_monthly_usage_for('2035-10-01') $$,
    $$ VALUES (3, 2, 0) $$,
    're-sync after a correction and a new circuit: 3 synced, 2 changed'
);

SELECT results_eq(
    $$ EXECUTE usage_for('2035-10-01') $$,
    $$ EXECUTE flows_for('2035-10-01') $$,
    're-synced month matches flows (corrected kWh and new circuit)'
);

SELECT results_eq(
    $$ SELECT * FROM myenergy.sync_flows_monthly_usage_for('2035-10-01') $$,
    $$ VALUES (3, 0, 0) $$,
    'second identical re-sync changes nothing'
);

SELECT results_eq(
    $$ EXECUTE usage_for('2035-11-01') $$,
    $$ VALUES ('d290f1ee-6c54-4b01-9d0f-003400000001'::uuid, 11::numeric),
              ('d290f1ee-6c54-4b01-9d0f-003400000002'::uuid, 21::numeric) $$,
    'syncing October leaves November alone'
);

--
-- A circuit that drops out of flows for the month is kept and reported.
--

DELETE FROM flows.circuit_interval_monthly
WHERE circuit_id = 'd290f1ee-6c54-4b01-9d0f-003400000002'
  AND month = '2035-10-01 00:00:00+00';

SELECT results_eq(
    $$ SELECT * FROM myenergy.sync_flows_monthly_usage_for('2035-10-01') $$,
    $$ VALUES (2, 0, 1) $$,
    'circuit missing from flows: reported as 1 orphaned'
);

SELECT results_eq(
    $$ SELECT kwh FROM myenergy.monthly_usage
       WHERE circuit_id = 'd290f1ee-6c54-4b01-9d0f-003400000002' AND month = '2035-10-01' $$,
    $$ VALUES (20.25::numeric) $$,
    'orphaned usage row is kept, not deleted'
);

--
-- Bad months are rejected.
--

SELECT throws_ok(
    $$ SELECT * FROM myenergy.sync_flows_monthly_usage_for('2035-10-15') $$,
    '22023',
    NULL,
    'a date that is not the first of a month is rejected'
);

SELECT throws_ok(
    $$ SELECT * FROM myenergy.sync_flows_monthly_usage_for(NULL) $$,
    '22023',
    NULL,
    'a NULL month is rejected'
);

-- The function pins its own time zone; the caller's is left as it was.
SELECT is(current_setting('TimeZone'), 'America/Los_Angeles', 'session time zone unchanged');

SELECT * FROM finish();

ROLLBACK;
