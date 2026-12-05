-- Verify supabase:0033_anon_least_privilege on pg

BEGIN;

DO $$
DECLARE
    bad text;
BEGIN
    -- anon: no write or RLS-bypassing privilege on any myenergy table
    SELECT string_agg(c.relname || ':' || p.priv, ', ') INTO bad
    FROM pg_class c
    CROSS JOIN unnest(ARRAY['INSERT','UPDATE','DELETE','TRUNCATE','TRIGGER','REFERENCES']) AS p(priv)
    WHERE c.relnamespace = 'myenergy'::regnamespace
      AND c.relkind IN ('r', 'p')
      AND has_table_privilege('anon', c.oid, p.priv);
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'anon still has table privileges: %', bad;
    END IF;

    -- authenticated: no RLS-bypassing table privilege
    SELECT string_agg(c.relname || ':' || p.priv, ', ') INTO bad
    FROM pg_class c
    CROSS JOIN unnest(ARRAY['TRUNCATE','TRIGGER','REFERENCES']) AS p(priv)
    WHERE c.relnamespace = 'myenergy'::regnamespace
      AND c.relkind IN ('r', 'p')
      AND has_table_privilege('authenticated', c.oid, p.priv);
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'authenticated still has table privileges: %', bad;
    END IF;

    -- anon keeps SELECT on the two tables with anon read policies
    IF NOT has_table_privilege('anon', 'myenergy.escos', 'SELECT')
       OR NOT has_table_privilege('anon', 'myenergy.regions', 'SELECT') THEN
        RAISE EXCEPTION 'anon lost SELECT on escos/regions';
    END IF;

    -- anon: no sequence usage
    IF has_sequence_privilege('anon', 'myenergy.account_number_seq', 'USAGE')
       OR has_sequence_privilege('anon', 'myenergy.account_number_seq', 'UPDATE') THEN
        RAISE EXCEPTION 'anon still has USAGE/UPDATE on account_number_seq';
    END IF;

    -- anon cannot execute the locked-down functions
    SELECT string_agg(f::text, ', ') INTO bad
    FROM unnest(ARRAY[
        'myenergy.auth_user_id_for_customer(text)',
        'myenergy.email_for_auth_user_id(text)',
        'myenergy.get_property_owners_for_auth_user(text)',
        'myenergy.submittable_payments()',
        'myenergy.submittable_gifts()',
        'myenergy.monthly_solar_credits_unapplied(text)',
        'myenergy.notify(text,jsonb)',
        'myenergy.notify_encrypted(text,text,text)',
        'myenergy.log_customer_event(text,myenergy.customers,myenergy.customers)',
        'myenergy.log_payment_event(text,myenergy.payments,myenergy.payments)',
        'myenergy.log_postgres_notification(text,text,text)',
        'myenergy.get_contract_terms_for_esco(text)',
        'myenergy.solar_credit_tariff_by_esco(uuid)'
    ]::regprocedure[]) AS f
    WHERE has_function_privilege('anon', f, 'EXECUTE');
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'anon can still execute: %', bad;
    END IF;

    -- the roles that call them still can
    IF NOT has_function_privilege('public_backend', 'myenergy.submittable_payments()', 'EXECUTE')
       OR NOT has_function_privilege('public_backend', 'myenergy.email_for_auth_user_id(text)', 'EXECUTE')
       OR NOT has_function_privilege('public_backend', 'myenergy.log_postgres_notification(text,text,text)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'myenergy.get_property_owners_for_auth_user(text)', 'EXECUTE')
       OR NOT has_function_privilege('public_backend', 'myenergy.get_property_owners_for_auth_user(text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'a required caller lost EXECUTE';
    END IF;
END
$$;

ROLLBACK;
