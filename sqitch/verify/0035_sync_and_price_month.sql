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
END;
$$;

ROLLBACK;
