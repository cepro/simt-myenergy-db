-- Revert supabase:0035_sync_and_price_month from pg

BEGIN;

DROP FUNCTION IF EXISTS myenergy.sync_and_price_month(date);

-- The JWT-claim lookups go back to PUBLIC, as before 0035.
GRANT EXECUTE ON FUNCTION
    myenergy.customer(),
    myenergy.accounts(),
    myenergy.properties_by_account(),
    myenergy.properties_owned(),
    myenergy.circuits()
    TO PUBLIC;
REVOKE EXECUTE ON FUNCTION
    myenergy.customer(),
    myenergy.accounts(),
    myenergy.properties_by_account(),
    myenergy.properties_owned(),
    myenergy.circuits()
    FROM public_backend;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'grafanareader') THEN
        REVOKE EXECUTE ON FUNCTION
            myenergy.customer(),
            myenergy.accounts(),
            myenergy.properties_by_account(),
            myenergy.properties_owned(),
            myenergy.circuits()
            FROM grafanareader;
    END IF;
END
$$;

DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'interval_import') THEN
        REVOKE USAGE ON SCHEMA myenergy FROM interval_import;
    END IF;
END
$$;

COMMIT;
