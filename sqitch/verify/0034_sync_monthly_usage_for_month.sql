-- Verify supabase:0034_sync_monthly_usage_for_month on pg

BEGIN;

DO $$
BEGIN
    IF to_regprocedure('myenergy.sync_flows_monthly_usage_for(date)') IS NULL THEN
        RAISE EXCEPTION 'myenergy.sync_flows_monthly_usage_for(date) is missing';
    END IF;

    IF has_function_privilege('anon', 'myenergy.sync_flows_monthly_usage_for(date)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'myenergy.sync_flows_monthly_usage_for(date)', 'EXECUTE') THEN
        RAISE EXCEPTION 'myenergy.sync_flows_monthly_usage_for(date) must not be executable by anon or authenticated';
    END IF;
END;
$$;

ROLLBACK;
