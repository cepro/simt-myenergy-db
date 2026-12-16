-- Deploy supabase:0034_sync_monthly_usage_for_month to pg
--
-- myenergy.sync_flows_monthly_usage_for(month date): sync one month of
-- flows.circuit_interval_monthly into myenergy.monthly_usage, whether or not
-- that month has been synced before.
--
-- Why: the existing myenergy.sync_flows_to_public_monthly_usage() only copies
-- rows with month > MAX(month) already in monthly_usage. Once a month has been
-- synced it is never touched again, so:
--   * re-importing a month (late files) updates flows but not monthly_usage;
--   * a circuit that first appears in an already-synced month is never added;
--   * an older missing month is skipped once any later month is synced.
-- monthly_costs_compute(month) then prices the stale usage. This has already
-- happened in production: on 2026-11-25 WLCE's October was synced first, so
-- when HMCE ran MAX(month) was already 2026-10-01 and HMCE's October usage
-- (106 circuits) and costs were never written.
--
-- The new function upserts every flows row for the given month. Rows whose
-- kWh is unchanged are left alone, so a second run with the same flows data
-- writes nothing.
--
-- Rows in monthly_usage for the month that are no longer in flows (a circuit
-- that dropped out, e.g. after a register remap or a manual delete) are kept,
-- not deleted: deleting the usage would not remove the matching
-- monthly_costs row, so it would leave a cost with no usage behind it. They
-- are counted in the result and raised as a WARNING for a person to resolve.
--
-- Returns one row:
--   synced   - flows rows for the month
--   changed  - monthly_usage rows inserted, or updated because kWh differed
--   orphaned - monthly_usage rows for the month with no flows row (kept)
--
-- The month must be the first of a month. flows buckets months at UTC
-- midnight (time_bucket on timestamptz), so the function runs with TimeZone
-- UTC: the result does not depend on the caller's session time zone.
--
-- Access: no grants. Only the owner (the admin role) can execute it. The
-- interval import job's role gets it later through a SECURITY DEFINER wrapper
-- (sync_and_price_month), in a separate migration once that role exists.
--
-- sync_flows_to_public_monthly_usage() is unchanged; it stays for whatever
-- still calls it.

BEGIN;

CREATE FUNCTION myenergy.sync_flows_monthly_usage_for(p_month date)
RETURNS TABLE (synced integer, changed integer, orphaned integer)
LANGUAGE plpgsql
SET search_path = pg_catalog, pg_temp
SET "TimeZone" = 'UTC'
AS $$
BEGIN
    IF p_month IS NULL OR p_month <> date_trunc('month', p_month)::date THEN
        RAISE EXCEPTION 'sync_flows_monthly_usage_for: month must be the first of a month, got %',
            coalesce(p_month::text, 'NULL')
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    SELECT count(*)::integer INTO synced
    FROM flows.circuit_interval_monthly cim
    WHERE cim.month = p_month::timestamptz;

    INSERT INTO myenergy.monthly_usage AS mu (circuit_id, month, kwh)
    SELECT cim.circuit_id, cim.month::date, cim.kwh
    FROM flows.circuit_interval_monthly cim
    WHERE cim.month = p_month::timestamptz
    ON CONFLICT (circuit_id, month) DO UPDATE
        SET kwh = EXCLUDED.kwh
        WHERE mu.kwh IS DISTINCT FROM EXCLUDED.kwh;
    GET DIAGNOSTICS changed = ROW_COUNT;

    SELECT count(*)::integer INTO orphaned
    FROM myenergy.monthly_usage mu
    WHERE mu.month = p_month
      AND NOT EXISTS (
          SELECT 1
          FROM flows.circuit_interval_monthly cim
          WHERE cim.circuit_id = mu.circuit_id
            AND cim.month = p_month::timestamptz
      );

    IF orphaned > 0 THEN
        RAISE WARNING 'sync_flows_monthly_usage_for(%): % monthly_usage row(s) have no flows row for the month; kept, not deleted',
            p_month, orphaned;
    END IF;

    RETURN NEXT;
END;
$$;

ALTER FUNCTION myenergy.sync_flows_monthly_usage_for(date) OWNER TO :"adminrole";

REVOKE ALL ON FUNCTION myenergy.sync_flows_monthly_usage_for(date) FROM PUBLIC;

COMMENT ON FUNCTION myenergy.sync_flows_monthly_usage_for(date) IS
    'Upsert one month of flows.circuit_interval_monthly into myenergy.monthly_usage (re-runnable; keeps and reports rows no longer in flows). Returns synced, changed, orphaned.';

COMMIT;
