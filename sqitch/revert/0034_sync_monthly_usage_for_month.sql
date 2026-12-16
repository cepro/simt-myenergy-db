-- Revert supabase:0034_sync_monthly_usage_for_month from pg

BEGIN;

DROP FUNCTION IF EXISTS myenergy.sync_flows_monthly_usage_for(date);

COMMIT;
