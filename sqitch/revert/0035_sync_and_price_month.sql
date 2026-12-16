-- Revert supabase:0035_sync_and_price_month from pg

BEGIN;

DROP FUNCTION IF EXISTS myenergy.sync_and_price_month(date);

DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'interval_import') THEN
        REVOKE USAGE ON SCHEMA myenergy FROM interval_import;
    END IF;
END
$$;

COMMIT;
