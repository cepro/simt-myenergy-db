-- Deploy supabase:0035_sync_and_price_month to pg
--
-- myenergy.sync_and_price_month(month date): the billing step of the scheduled
-- monthly interval import, callable by the job's own role, interval_import.
--   1. myenergy.sync_flows_monthly_usage_for(month) (0034): bring the month's
--      monthly_usage in line with flows.circuit_interval_monthly. Rows no
--      longer in flows are kept and reported as orphaned (0034's behaviour).
--   2. myenergy.monthly_costs_compute(month): price the month's usage.
--   3. List the customers it left unpriced: occupier customers with usage in
--      the month (the same joins monthly_costs_compute uses) and no
--      monthly_costs row for it. monthly_costs_compute skips a customer with
--      no tariff with only a NOTICE; this makes them visible.
--
-- Why a SECURITY DEFINER wrapper: every myenergy table that pricing reads or
-- writes has row-level security on, and the pricing functions are SECURITY
-- INVOKER. A role granted the tables but no policy on each would see no rows,
-- so pricing would "succeed" while pricing nothing. So the admin role owns
-- this function and interval_import may only execute it: no table grants, no
-- policies, no BYPASSRLS. (cepro/pythonutils
-- IntervalsImportProcess/design-scheduled-import-fly.md, "Billing: usage sync
-- and pricing" and open item 2; cepro/pythonutils#10.)
--
-- Runs in the caller's transaction, so the runner can record its "priced"
-- progress row in the same transaction: the sync, the pricing and the record
-- commit together or not at all. Re-running a month with the same flows data
-- changes no usage and writes the same costs.
--
-- Returns one row:
--   synced, changed, orphaned - from sync_flows_monthly_usage_for
--   priced             - customers with usage in the month and a
--                        monthly_costs row for it
--   unpriced           - customers with usage in the month and no
--                        monthly_costs row (no tariff)
--   unpriced_customers - jsonb array of {"customer_id", "esco"} for those,
--                        ordered by esco then customer_id; [] if none
--
-- Rejects NULL, +/-infinity (date_trunc keeps an infinite date as it is, so
-- -infinity would otherwise pass both checks), a date that isn't the first of
-- a month, and a month that hasn't ended yet (UTC): the job only imports
-- completed months, and pricing a month that is still running would price
-- part of it.
--
-- Also locks the five JWT-claim lookups (customer(), accounts(),
-- properties_by_account(), properties_owned(), circuits()) to their real
-- callers. They are SECURITY DEFINER, read the session's email claim, and
-- were executable by PUBLIC, so the USAGE on myenergy granted below would let
-- an interval_import login set request.jwt.claim.email and map a customer's
-- email to their customer, account, property and circuit ids, then link the
-- circuits to interval usage it can read in flows. Their callers are the RLS
-- policies on the myenergy tables, which apply to authenticated,
-- public_backend and grafanareader (postgraphile inherits from the first
-- two); anon, authenticated and service_role already have explicit grants
-- (0000). Every other SECURITY DEFINER function in myenergy that PUBLIC can
-- execute returns trigger and can't be called directly.
--
-- Runs with TimeZone UTC, a fixed search_path, and client_min_messages
-- warning (monthly_costs_compute raises several NOTICEs per usage row;
-- WARNINGs for orphaned rows and unpriced customers still come through).
--
-- Needs the interval_import role, created by flows-db
-- 0007_interval_import_role_and_progress: deploy that first.

BEGIN;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'interval_import') THEN
        RAISE EXCEPTION 'role interval_import does not exist: deploy flows-db 0007_interval_import_role_and_progress first';
    END IF;
END
$$;

CREATE FUNCTION myenergy.sync_and_price_month(p_month date)
RETURNS TABLE (synced integer, changed integer, orphaned integer,
               priced integer, unpriced integer, unpriced_customers jsonb)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
SET "TimeZone" = 'UTC'
SET client_min_messages = 'warning'
AS $$
BEGIN
    IF p_month IS NULL OR NOT isfinite(p_month)
       OR p_month <> date_trunc('month', p_month)::date THEN
        RAISE EXCEPTION 'sync_and_price_month: month must be the first of a month, got %',
            coalesce(p_month::text, 'NULL')
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    IF p_month >= date_trunc('month', now())::date THEN
        RAISE EXCEPTION 'sync_and_price_month: % has not ended yet (UTC); only completed months are priced',
            p_month
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    SELECT s.synced, s.changed, s.orphaned
    INTO synced, changed, orphaned
    FROM myenergy.sync_flows_monthly_usage_for(p_month) s;

    PERFORM myenergy.monthly_costs_compute(p_month);

    WITH customers AS (
        SELECT ca.customer AS customer_id, min(e.code) AS esco
        FROM myenergy.monthly_usage mu
        JOIN myenergy.circuit_meter cm ON cm.circuit_id = mu.circuit_id
        JOIN myenergy.circuits c ON c.id = cm.circuit_id
        JOIN myenergy.properties p ON p.supply_meter = cm.meter_id
        JOIN myenergy.accounts a ON a.property = p.id
        JOIN myenergy.escos e ON e.id = p.esco
        JOIN myenergy.customer_accounts ca ON ca.account = a.id
        WHERE mu.month = p_month
          AND ca."role" = 'occupier'
        GROUP BY ca.customer
    ), checked AS (
        SELECT cu.customer_id, cu.esco,
               EXISTS (SELECT 1 FROM myenergy.monthly_costs mc
                       WHERE mc.customer_id = cu.customer_id
                         AND mc.month = p_month) AS has_costs
        FROM customers cu
    )
    SELECT count(*) FILTER (WHERE ch.has_costs)::integer,
           count(*) FILTER (WHERE NOT ch.has_costs)::integer,
           coalesce(jsonb_agg(jsonb_build_object('customer_id', ch.customer_id,
                                                 'esco', ch.esco)
                              ORDER BY ch.esco, ch.customer_id)
                        FILTER (WHERE NOT ch.has_costs),
                    '[]'::jsonb)
    INTO priced, unpriced, unpriced_customers
    FROM checked ch;

    IF unpriced > 0 THEN
        RAISE WARNING 'sync_and_price_month(%): % customer(s) with usage were not priced (no tariff?): %',
            p_month, unpriced, unpriced_customers;
    END IF;

    RETURN NEXT;
END;
$$;

ALTER FUNCTION myenergy.sync_and_price_month(date) OWNER TO :"adminrole";

REVOKE ALL ON FUNCTION myenergy.sync_and_price_month(date) FROM PUBLIC;

-- The import job's role: this function and nothing else in myenergy. USAGE on
-- the schema is needed to call a function in it; it gives no table access.
GRANT USAGE ON SCHEMA myenergy TO interval_import;
GRANT EXECUTE ON FUNCTION myenergy.sync_and_price_month(date) TO interval_import;

-- The JWT-claim lookups: callers of the RLS policies only (see above).
REVOKE EXECUTE ON FUNCTION
    myenergy.customer(),
    myenergy.accounts(),
    myenergy.properties_by_account(),
    myenergy.properties_owned(),
    myenergy.circuits()
    FROM PUBLIC;
GRANT EXECUTE ON FUNCTION
    myenergy.customer(),
    myenergy.accounts(),
    myenergy.properties_by_account(),
    myenergy.properties_owned(),
    myenergy.circuits()
    TO public_backend;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'grafanareader') THEN
        GRANT EXECUTE ON FUNCTION
            myenergy.customer(),
            myenergy.accounts(),
            myenergy.properties_by_account(),
            myenergy.properties_owned(),
            myenergy.circuits()
            TO grafanareader;
    END IF;
END
$$;

COMMENT ON FUNCTION myenergy.sync_and_price_month(date) IS
    'Interval import billing step: sync_flows_monthly_usage_for(month), then monthly_costs_compute(month), then report customers left unpriced. Completed months only. Returns synced, changed, orphaned, priced, unpriced, unpriced_customers. SECURITY DEFINER; executable by interval_import only.';

COMMIT;
