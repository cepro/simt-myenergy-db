BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap SCHEMA extensions;

SET search_path TO myenergy, extensions, public;

SELECT plan(38);

SELECT is((SELECT current_role), 'tsdbadmin', 'initial role');

--
-- 0035: myenergy.sync_and_price_month(month) syncs one month of flows usage
-- (0034), prices it, and reports the customers left unpriced. It is the only
-- thing in myenergy the interval import role (interval_import) can execute.
--
-- As in 015, flows.circuit_interval_monthly (a continuous aggregate) is
-- swapped for a plain table for the test; the ROLLBACK restores it.
--
-- Fixture: two seed hmce customers.
--   P (b4cf2b22...) has a tariff: unit 0.21330 / standing 0.67210 from
--     2024-07, unit 0.23370 / standing 0.68120 from 2024-10.
--     Circuits: power a58ec474..., heat 2c9a4295...
--   U (plot02owner-hmce@change.me; the seed gives it a random id) has no
--     tariff. Circuit: power 35abdd60...
-- Months: 2024-11 (the "later" month, 30 days) and 2024-08 (the "earlier"
-- month, 31 days). Seed usage and costs for both months are cleared first so
-- the counts below are exact.
--
-- The calls run as interval_import; results are kept in temp tables and
-- checked as the admin role.
--

SET TimeZone = 'America/Los_Angeles';

ALTER MATERIALIZED VIEW flows.circuit_interval_monthly RENAME TO circuit_interval_monthly_0035_real;

CREATE TABLE flows.circuit_interval_monthly (
    circuit_id uuid,
    month timestamptz,
    kwh numeric
);

DELETE FROM myenergy.monthly_costs WHERE month IN ('2024-08-01', '2024-11-01');
DELETE FROM myenergy.monthly_usage WHERE month IN ('2024-08-01', '2024-11-01');

INSERT INTO flows.circuit_interval_monthly (circuit_id, month, kwh) VALUES
    ('a58ec474-f74e-4f62-b2a9-7495cd15da2d', '2024-11-01 00:00:00+00', 100),  -- P power
    ('2c9a4295-0e87-480e-bf3a-505eac8db530', '2024-11-01 00:00:00+00', 50),   -- P heat
    ('35abdd60-78a8-4374-91b0-28a0fa47d69b', '2024-11-01 00:00:00+00', 10),   -- U power
    ('a58ec474-f74e-4f62-b2a9-7495cd15da2d', '2024-08-01 00:00:00+00', 40);   -- P power

PREPARE costs_for(date) AS
    SELECT customer_id, power, heat, standing_charge, total
    FROM myenergy.monthly_costs
    WHERE month = $1
    ORDER BY customer_id;

PREPARE usage_for(date) AS
    SELECT circuit_id, kwh FROM myenergy.monthly_usage
    WHERE month = $1
    ORDER BY circuit_id;

PREPARE flows_for(date) AS
    SELECT circuit_id, kwh FROM flows.circuit_interval_monthly
    WHERE month = ($1::timestamp AT TIME ZONE 'UTC')
    ORDER BY circuit_id;

--
-- Access
--

SELECT ok(
    has_function_privilege('interval_import', 'myenergy.sync_and_price_month(date)', 'EXECUTE'),
    'interval_import can execute sync_and_price_month'
);

SELECT ok(
    NOT has_function_privilege('anon', 'myenergy.sync_and_price_month(date)', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'myenergy.sync_and_price_month(date)', 'EXECUTE')
    AND NOT has_function_privilege('public_backend', 'myenergy.sync_and_price_month(date)', 'EXECUTE')
    AND NOT has_function_privilege('grafanareader', 'myenergy.sync_and_price_month(date)', 'EXECUTE')
    AND NOT has_function_privilege('flows', 'myenergy.sync_and_price_month(date)', 'EXECUTE'),
    'no other role can execute sync_and_price_month'
);

SELECT ok(
    NOT has_function_privilege('interval_import', 'myenergy.sync_flows_monthly_usage_for(date)', 'EXECUTE'),
    'interval_import cannot execute sync_flows_monthly_usage_for directly'
);

SELECT ok(
    NOT has_table_privilege('interval_import', 'myenergy.monthly_usage', 'SELECT')
    AND NOT has_table_privilege('interval_import', 'myenergy.monthly_usage', 'INSERT')
    AND NOT has_table_privilege('interval_import', 'myenergy.monthly_costs', 'SELECT')
    AND NOT has_table_privilege('interval_import', 'myenergy.monthly_costs', 'UPDATE')
    AND NOT has_table_privilege('interval_import', 'myenergy.customer_tariffs', 'SELECT'),
    'interval_import has no myenergy table privileges'
);

SELECT ok(
    NOT has_schema_privilege('interval_import', 'myenergy', 'CREATE'),
    'interval_import cannot create objects in myenergy'
);

--
-- The five JWT-claim lookups (SECURITY DEFINER, read the session's email
-- claim) are no longer PUBLIC: the USAGE on myenergy above must not let
-- interval_import map an email to a customer's ids. The roles the RLS
-- policies apply to keep them.
--

CREATE TEMP TABLE jwt_lookups AS
SELECT unnest(ARRAY['myenergy.customer()', 'myenergy.accounts()',
                    'myenergy.properties_by_account()', 'myenergy.properties_owned()',
                    'myenergy.circuits()']::regprocedure[]) AS fn;

SELECT ok(
    NOT EXISTS (SELECT 1 FROM jwt_lookups l, pg_proc p, aclexplode(p.proacl) a
                WHERE p.oid = l.fn AND a.privilege_type = 'EXECUTE' AND a.grantee = 0),
    'PUBLIC cannot execute the JWT-claim lookups'
);

SELECT ok(
    NOT EXISTS (SELECT 1 FROM jwt_lookups l
                WHERE has_function_privilege('interval_import', l.fn, 'EXECUTE')),
    'interval_import cannot execute the JWT-claim lookups'
);

SELECT ok(
    NOT EXISTS (SELECT 1 FROM jwt_lookups l,
                       unnest(ARRAY['authenticated', 'public_backend', 'grafanareader',
                                    'postgraphile', 'service_role']) r
                WHERE NOT has_function_privilege(r, l.fn, 'EXECUTE')),
    'the RLS policy roles (and postgraphile through them) keep the JWT-claim lookups'
);

-- As interval_import, with a customer's email claim set: refused.
SET LOCAL ROLE interval_import;
SELECT set_config('request.jwt.claim.email', 'own11_13@wl.ce', true);
SAVEPOINT lookups;
DO $$
DECLARE
    fn text;
    refused int := 0;
BEGIN
    FOREACH fn IN ARRAY ARRAY['customer', 'accounts', 'properties_by_account',
                              'properties_owned', 'circuits'] LOOP
        BEGIN
            EXECUTE format('SELECT myenergy.%I()', fn);
        EXCEPTION WHEN insufficient_privilege THEN
            refused := refused + 1;
        END;
    END LOOP;
    EXECUTE format('CREATE TEMP TABLE lookup_refused AS SELECT %s AS n', refused);
END;
$$;
RELEASE SAVEPOINT lookups;
RESET ROLE;

SELECT is((SELECT n FROM lookup_refused), 5,
          'interval_import with an email claim set is refused all five lookups');

-- The policies that call them still work for their roles.
SELECT set_config('request.jwt.claim.email', 'own11_13@wl.ce', true);
SET LOCAL ROLE authenticated;
CREATE TEMP TABLE policy_authenticated AS
    SELECT (SELECT count(*) FROM myenergy.properties)
         + (SELECT count(*) FROM myenergy.customer_accounts) AS n;
RESET ROLE;
SET LOCAL ROLE public_backend;
CREATE TEMP TABLE policy_public_backend AS
    SELECT count(*) AS n FROM myenergy.properties;
RESET ROLE;
-- grafanareader isn't run here: in this build it has no USAGE on schema auth,
-- so these policies fail for it at auth.email() whatever 0035 does. Its
-- EXECUTE on the lookups is checked above.
SELECT set_config('request.jwt.claim.email', NULL, true);

SELECT ok((SELECT n > 0 FROM policy_authenticated),
          'authenticated: policies calling the lookups still return the customer''s rows');
SELECT ok((SELECT n > 0 FROM policy_public_backend),
          'public_backend: policies calling the lookups still work');

SET LOCAL ROLE interval_import;
SAVEPOINT direct;
DO $$
BEGIN
    PERFORM myenergy.monthly_costs_compute('2024-11-01');
    RAISE EXCEPTION 'monthly_costs_compute ran as interval_import';
EXCEPTION WHEN insufficient_privilege THEN
    NULL;
END;
$$;
RELEASE SAVEPOINT direct;
RESET ROLE;

SELECT pass('interval_import cannot run monthly_costs_compute directly (no table access)');

--
-- The later month is priced first.
--

SET LOCAL ROLE interval_import;
CREATE TEMP TABLE r_nov_1 AS SELECT * FROM myenergy.sync_and_price_month('2024-11-01');
RESET ROLE;

SELECT results_eq(
    $$ SELECT synced, changed, orphaned, priced, unpriced FROM r_nov_1 $$,
    $$ VALUES (3, 3, 0, 1, 1) $$,
    'later month: 3 synced, 3 changed, 0 orphaned, 1 priced, 1 unpriced'
);

SELECT is(
    (SELECT unpriced_customers FROM r_nov_1),
    jsonb_build_array(jsonb_build_object(
        'customer_id', (SELECT id FROM myenergy.customers WHERE email = 'plot02owner-hmce@change.me'),
        'esco', 'hmce')),
    'the customer with no tariff is reported as unpriced, with its esco'
);

SELECT results_eq(
    $$ EXECUTE usage_for('2024-11-01') $$,
    $$ EXECUTE flows_for('2024-11-01') $$,
    'later month usage matches flows'
);

-- P: power 0.2337 * 100, heat 0.2337 * 50, standing 0.6812 * 30 days
SELECT results_eq(
    $$ EXECUTE costs_for('2024-11-01') $$,
    $$ VALUES ('b4cf2b22-cc04-4c86-a910-c601cfdfc244'::uuid,
               23.37000::numeric, 11.68500::numeric, 20.43600::numeric, 55.49100::numeric) $$,
    'later month costs: P priced from its tariff, U has no costs row'
);

--
-- The earlier month, then a re-import that corrects P's power, adds P's heat
-- circuit and adds U.
--

SET LOCAL ROLE interval_import;
CREATE TEMP TABLE r_aug_1 AS SELECT * FROM myenergy.sync_and_price_month('2024-08-01');
RESET ROLE;

SELECT results_eq(
    $$ SELECT synced, changed, orphaned, priced, unpriced, unpriced_customers FROM r_aug_1 $$,
    $$ VALUES (1, 1, 0, 1, 0, '[]'::jsonb) $$,
    'earlier month after the later one: 1 synced, 1 changed, nothing unpriced'
);

-- P: power 0.2133 * 40, standing 0.6721 * 31 days
SELECT results_eq(
    $$ EXECUTE costs_for('2024-08-01') $$,
    $$ VALUES ('b4cf2b22-cc04-4c86-a910-c601cfdfc244'::uuid,
               8.53200::numeric, NULL::numeric, 20.83510::numeric, 29.36710::numeric) $$,
    'earlier month costs'
);

UPDATE flows.circuit_interval_monthly SET kwh = 45
WHERE circuit_id = 'a58ec474-f74e-4f62-b2a9-7495cd15da2d'
  AND month = '2024-08-01 00:00:00+00';

INSERT INTO flows.circuit_interval_monthly (circuit_id, month, kwh) VALUES
    ('2c9a4295-0e87-480e-bf3a-505eac8db530', '2024-08-01 00:00:00+00', 20),
    ('35abdd60-78a8-4374-91b0-28a0fa47d69b', '2024-08-01 00:00:00+00', 5);

SET LOCAL ROLE interval_import;
CREATE TEMP TABLE r_aug_2 AS SELECT * FROM myenergy.sync_and_price_month('2024-08-01');
RESET ROLE;

SELECT results_eq(
    $$ SELECT synced, changed, orphaned, priced, unpriced FROM r_aug_2 $$,
    $$ VALUES (3, 3, 0, 1, 1) $$,
    're-run after a correction and new circuits: 3 synced, 3 changed, 1 unpriced'
);

SELECT results_eq(
    $$ EXECUTE usage_for('2024-08-01') $$,
    $$ EXECUTE flows_for('2024-08-01') $$,
    're-run: earlier month usage matches flows (corrected kWh, new circuits)'
);

-- P: power 0.2133 * 45, heat 0.2133 * 20, standing unchanged
SELECT results_eq(
    $$ EXECUTE costs_for('2024-08-01') $$,
    $$ VALUES ('b4cf2b22-cc04-4c86-a910-c601cfdfc244'::uuid,
               9.59850::numeric, 4.26600::numeric, 20.83510::numeric, 34.69960::numeric) $$,
    're-run: earlier month costs follow the corrected usage'
);

CREATE TEMP TABLE costs_aug_2 AS
    SELECT customer_id, power, heat, standing_charge, total,
           microgrid_power, microgrid_heat, microgrid_standing_charge, microgrid_total,
           benchmark_power, benchmark_heat, benchmark_standing_charge, benchmark_total
    FROM myenergy.monthly_costs WHERE month = '2024-08-01';

SET LOCAL ROLE interval_import;
CREATE TEMP TABLE r_aug_3 AS SELECT * FROM myenergy.sync_and_price_month('2024-08-01');
RESET ROLE;

SELECT results_eq(
    $$ SELECT synced, changed, orphaned, priced, unpriced FROM r_aug_3 $$,
    $$ VALUES (3, 0, 0, 1, 1) $$,
    'second identical re-run changes no usage'
);

SELECT results_eq(
    $$ EXECUTE usage_for('2024-08-01') $$,
    $$ EXECUTE flows_for('2024-08-01') $$,
    'second identical re-run: usage still matches flows'
);

SELECT set_eq(
    $$ SELECT customer_id, power, heat, standing_charge, total,
              microgrid_power, microgrid_heat, microgrid_standing_charge, microgrid_total,
              benchmark_power, benchmark_heat, benchmark_standing_charge, benchmark_total
       FROM myenergy.monthly_costs WHERE month = '2024-08-01' $$,
    $$ SELECT * FROM costs_aug_2 $$,
    'second identical re-run: costs identical (all columns)'
);

SELECT results_eq(
    $$ EXECUTE costs_for('2024-11-01') $$,
    $$ VALUES ('b4cf2b22-cc04-4c86-a910-c601cfdfc244'::uuid,
               23.37000::numeric, 11.68500::numeric, 20.43600::numeric, 55.49100::numeric) $$,
    'pricing the earlier month leaves the later month alone'
);

--
-- A circuit that drops out of flows is kept and reported (0034), and still
-- priced from the kept usage.
--

DELETE FROM flows.circuit_interval_monthly
WHERE circuit_id = '2c9a4295-0e87-480e-bf3a-505eac8db530'
  AND month = '2024-08-01 00:00:00+00';

SET LOCAL ROLE interval_import;
CREATE TEMP TABLE r_aug_4 AS SELECT * FROM myenergy.sync_and_price_month('2024-08-01');
RESET ROLE;

SELECT results_eq(
    $$ SELECT synced, changed, orphaned FROM r_aug_4 $$,
    $$ VALUES (2, 0, 1) $$,
    'circuit missing from flows: reported as 1 orphaned'
);

SELECT results_eq(
    $$ SELECT kwh FROM myenergy.monthly_usage
       WHERE circuit_id = '2c9a4295-0e87-480e-bf3a-505eac8db530' AND month = '2024-08-01' $$,
    $$ VALUES (20::numeric) $$,
    'orphaned usage row is kept, not deleted'
);

--
-- Bad months are rejected.
--

SET LOCAL ROLE interval_import;

SAVEPOINT bad;
DO $$
BEGIN
    PERFORM myenergy.sync_and_price_month('2024-08-15');
EXCEPTION WHEN invalid_parameter_value THEN
    CREATE TEMP TABLE bad_mid_month AS SELECT true AS rejected;
END;
$$;
DO $$
BEGIN
    PERFORM myenergy.sync_and_price_month(NULL);
EXCEPTION WHEN invalid_parameter_value THEN
    CREATE TEMP TABLE bad_null AS SELECT true AS rejected;
END;
$$;
DO $$
BEGIN
    PERFORM myenergy.sync_and_price_month(date_trunc('month', now() AT TIME ZONE 'UTC')::date);
EXCEPTION WHEN invalid_parameter_value THEN
    CREATE TEMP TABLE bad_current AS SELECT true AS rejected;
END;
$$;
DO $$
BEGIN
    PERFORM myenergy.sync_and_price_month('2035-01-01');
EXCEPTION WHEN invalid_parameter_value THEN
    CREATE TEMP TABLE bad_future AS SELECT true AS rejected;
END;
$$;
RELEASE SAVEPOINT bad;

RESET ROLE;

SELECT ok((SELECT rejected FROM bad_mid_month), 'a date that is not the first of a month is rejected');
SELECT ok((SELECT rejected FROM bad_null), 'a NULL month is rejected');
SELECT ok((SELECT rejected FROM bad_current), 'the current month (UTC) is rejected');
SELECT ok((SELECT rejected FROM bad_future), 'a future month is rejected');

SELECT throws_ok(
    $$ SELECT * FROM myenergy.sync_and_price_month('2024-08-15') $$,
    '22023',
    NULL,
    'mid-month rejected with invalid_parameter_value'
);

-- date_trunc keeps an infinite date as it is, so these need their own check.
SELECT throws_ok(
    $$ SELECT * FROM myenergy.sync_and_price_month('-infinity') $$,
    '22023',
    NULL,
    '-infinity rejected with invalid_parameter_value'
);

SELECT throws_ok(
    $$ SELECT * FROM myenergy.sync_and_price_month('infinity') $$,
    '22023',
    'sync_and_price_month: month must be the first of a month, got infinity',
    'infinity rejected by the month check, not the completed-month check'
);

--
-- Settings are the function's own; the caller's are left as they were.
--

SELECT is(current_setting('TimeZone'), 'America/Los_Angeles', 'session time zone unchanged');
SELECT is(current_setting('client_min_messages'), 'notice', 'session client_min_messages unchanged');

SELECT ok(
    (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = 'myenergy.sync_and_price_month(date)'::regprocedure),
    'sync_and_price_month is SECURITY DEFINER'
);

SELECT * FROM finish();

ROLLBACK;
