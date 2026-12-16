-- Verify supabase:0035_sync_and_price_month on pg

BEGIN;

DO $$
DECLARE
    v_fn regprocedure := to_regprocedure('myenergy.sync_and_price_month(date)');
BEGIN
    IF v_fn IS NULL THEN
        RAISE EXCEPTION 'myenergy.sync_and_price_month(date) is missing';
    END IF;

    IF NOT (SELECT p.prosecdef FROM pg_catalog.pg_proc p WHERE p.oid = v_fn) THEN
        RAISE EXCEPTION 'myenergy.sync_and_price_month(date) must be SECURITY DEFINER';
    END IF;

    IF NOT has_function_privilege('interval_import', v_fn, 'EXECUTE')
       OR NOT has_schema_privilege('interval_import', 'myenergy', 'USAGE') THEN
        RAISE EXCEPTION 'interval_import must be able to execute myenergy.sync_and_price_month(date)';
    END IF;

    IF EXISTS (SELECT 1
               FROM pg_catalog.pg_proc p, aclexplode(p.proacl) a
               WHERE p.oid = v_fn
                 AND a.privilege_type = 'EXECUTE'
                 AND a.grantee NOT IN (p.proowner, 'interval_import'::regrole)) THEN
        RAISE EXCEPTION 'myenergy.sync_and_price_month(date) must be executable by its owner and interval_import only';
    END IF;

    IF has_schema_privilege('interval_import', 'myenergy', 'CREATE') THEN
        RAISE EXCEPTION 'interval_import must not have CREATE on schema myenergy';
    END IF;

    -- The JWT-claim lookups: not PUBLIC, not interval_import; still the
    -- policies' roles.
    IF EXISTS (SELECT 1
               FROM pg_catalog.pg_proc p, aclexplode(p.proacl) a
               WHERE p.oid IN ('myenergy.customer()'::regprocedure,
                               'myenergy.accounts()'::regprocedure,
                               'myenergy.properties_by_account()'::regprocedure,
                               'myenergy.properties_owned()'::regprocedure,
                               'myenergy.circuits()'::regprocedure)
                 AND a.privilege_type = 'EXECUTE'
                 AND a.grantee = 0) THEN
        RAISE EXCEPTION 'the myenergy JWT-claim lookups must not be executable by PUBLIC';
    END IF;

    IF has_function_privilege('interval_import', 'myenergy.customer()', 'EXECUTE')
       OR has_function_privilege('interval_import', 'myenergy.circuits()', 'EXECUTE') THEN
        RAISE EXCEPTION 'interval_import must not execute the myenergy JWT-claim lookups';
    END IF;

    IF NOT has_function_privilege('authenticated', 'myenergy.customer()', 'EXECUTE')
       OR NOT has_function_privilege('public_backend', 'myenergy.customer()', 'EXECUTE') THEN
        RAISE EXCEPTION 'authenticated and public_backend must execute the myenergy JWT-claim lookups';
    END IF;
END;
$$;

ROLLBACK;
