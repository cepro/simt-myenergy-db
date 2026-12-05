-- Deploy supabase:0033_anon_least_privilege to pg
--
-- Least privilege for the unauthenticated PostgREST role `anon` (the role
-- behind the public anon key that ships in the web app), plus the RLS-bypassing
-- table privileges of `authenticated`.
--
-- 1. Tables: anon held INSERT/UPDATE/DELETE/TRUNCATE/TRIGGER/REFERENCES on
--    every myenergy table (explicit grants from 0000_initial). RLS blocked
--    the row writes (no anon write policies exist), but TRUNCATE, TRIGGER and
--    REFERENCES are not subject to RLS. SELECT is kept: RLS gates it and the
--    only anon read policies (escos, regions) depend on it.
--    authenticated keeps its RLS-gated INSERT/UPDATE/DELETE (used by the app)
--    and loses TRUNCATE/TRIGGER/REFERENCES.
-- 2. Sequence account_number_seq: anon could nextval()/setval() it.
-- 3. Functions: these SECURITY DEFINER functions bypass RLS and were
--    executable by anon (mostly via the default PUBLIC EXECUTE), so anyone
--    with the public anon key could call them at /rest/v1/rpc/<fn>:
--      - auth_user_id_for_customer(email)  -> auth user id + phone for an email
--      - email_for_auth_user_id(id)        -> email for an auth user id
--      - get_property_owners_for_auth_user(email) -> owner customer ids
--      - submittable_payments()/submittable_gifts() -> pending payments/gifts
--      - monthly_solar_credits_unapplied(month) -> unapplied solar credits
--      - notify(channel, payload)          -> rows into the notification outbox,
--                                             which the scheduler encrypts and
--                                             NOTIFYs to the Java service and
--                                             resend-middleware every minute
--      - log_customer_event / log_payment_event / log_postgres_notification
--                                          -> forge audit/log rows
--    plus the SECURITY INVOKER notify_encrypted() (arbitrary-channel NOTIFY)
--    and two reference-data readers (contract terms, solar credit tariff).
--    EXECUTE is revoked from PUBLIC and anon and granted only to the roles
--    that call them:
--      - public_backend: the Java service's PostgREST JWT (SupabaseRestClient)
--      - authenticated/public_backend/grafanareader: RLS policies on
--        myenergy.customers call get_property_owners_for_auth_user()
--      - service_role: kept wherever PUBLIC previously covered it
--    In-database callers (notify_topup_*, *_log_on_trigger) are all SECURITY
--    DEFINER owned by tsdbadmin, so they keep working. notify_encrypted() is
--    called over JDBC as tsdbadmin (Java notifier, scheduler outbox job).
--    monthly_solar_credits_unapplied() is left with no grantee: the solar
--    credit apply flow is disabled (solar contracts ended 2026-09-22), and
--    0030's anon grant assumed Java runs as anon; it runs as public_backend.
--
-- myenergy has no ALTER DEFAULT PRIVILEGES entries for anon; the grants came
-- from explicit GRANTs. New changes must not GRANT to anon unless a pre-login
-- flow needs it.

BEGIN;

-- 1. Tables -----------------------------------------------------------------
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, TRIGGER, REFERENCES
    ON ALL TABLES IN SCHEMA myenergy FROM anon;

REVOKE TRUNCATE, TRIGGER, REFERENCES
    ON ALL TABLES IN SCHEMA myenergy FROM authenticated;

-- 2. Sequences ---------------------------------------------------------------
REVOKE USAGE, UPDATE ON ALL SEQUENCES IN SCHEMA myenergy FROM anon;

-- 3. Functions ---------------------------------------------------------------
REVOKE EXECUTE ON FUNCTION
    myenergy.auth_user_id_for_customer(text),
    myenergy.email_for_auth_user_id(text),
    myenergy.get_property_owners_for_auth_user(text),
    myenergy.submittable_payments(),
    myenergy.submittable_gifts(),
    myenergy.monthly_solar_credits_unapplied(text),
    myenergy.notify(text, jsonb),
    myenergy.notify_encrypted(text, text, text),
    myenergy.log_customer_event(text, myenergy.customers, myenergy.customers),
    myenergy.log_payment_event(text, myenergy.payments, myenergy.payments),
    myenergy.log_postgres_notification(text, text, text),
    myenergy.get_contract_terms_for_esco(text),
    myenergy.solar_credit_tariff_by_esco(uuid)
    FROM PUBLIC, anon;

-- Java service (public_backend) RPCs; service_role kept as before.
GRANT EXECUTE ON FUNCTION
    myenergy.auth_user_id_for_customer(text),
    myenergy.email_for_auth_user_id(text),
    myenergy.submittable_payments(),
    myenergy.submittable_gifts(),
    myenergy.log_postgres_notification(text, text, text),
    myenergy.get_contract_terms_for_esco(text),
    myenergy.solar_credit_tariff_by_esco(uuid)
    TO public_backend, service_role;

-- Reference data shown to logged-in customers.
GRANT EXECUTE ON FUNCTION
    myenergy.get_contract_terms_for_esco(text),
    myenergy.solar_credit_tariff_by_esco(uuid)
    TO authenticated;

-- Called from the RLS policies on myenergy.customers, which apply to
-- authenticated, public_backend and grafanareader.
GRANT EXECUTE ON FUNCTION myenergy.get_property_owners_for_auth_user(text)
    TO authenticated, public_backend, service_role;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'grafanareader') THEN
        GRANT EXECUTE ON FUNCTION myenergy.get_property_owners_for_auth_user(text) TO grafanareader;
    END IF;
END
$$;

-- Internal plumbing: owner (tsdbadmin) and service_role only.
GRANT EXECUTE ON FUNCTION
    myenergy.notify(text, jsonb),
    myenergy.notify_encrypted(text, text, text),
    myenergy.log_customer_event(text, myenergy.customers, myenergy.customers),
    myenergy.log_payment_event(text, myenergy.payments, myenergy.payments)
    TO service_role;

COMMIT;
