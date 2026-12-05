-- Revert supabase:0033_anon_least_privilege from pg
--
-- Restores the exact pre-0033 privileges, captured from MGF on 2026-12-05
-- (local matched MGF).

BEGIN;

-- 3. Functions ----------------------------------------------------------------
-- Drop the explicit grants 0033 added (none of these roles had an explicit
-- grant on these functions before; they were covered by PUBLIC).
REVOKE EXECUTE ON FUNCTION
    myenergy.auth_user_id_for_customer(text),
    myenergy.email_for_auth_user_id(text),
    myenergy.submittable_payments(),
    myenergy.submittable_gifts(),
    myenergy.log_postgres_notification(text, text, text),
    myenergy.get_contract_terms_for_esco(text),
    myenergy.solar_credit_tariff_by_esco(uuid),
    myenergy.get_property_owners_for_auth_user(text),
    myenergy.notify(text, jsonb),
    myenergy.notify_encrypted(text, text, text),
    myenergy.log_customer_event(text, myenergy.customers, myenergy.customers),
    myenergy.log_payment_event(text, myenergy.payments, myenergy.payments)
    FROM public_backend, service_role, authenticated;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'grafanareader') THEN
        REVOKE EXECUTE ON FUNCTION myenergy.get_property_owners_for_auth_user(text) FROM grafanareader;
    END IF;
END
$$;

-- Pre-0033: EXECUTE via PUBLIC (default ACL) on all but
-- monthly_solar_credits_unapplied, which 0030 limited to anon.
GRANT EXECUTE ON FUNCTION
    myenergy.auth_user_id_for_customer(text),
    myenergy.email_for_auth_user_id(text),
    myenergy.get_property_owners_for_auth_user(text),
    myenergy.submittable_payments(),
    myenergy.submittable_gifts(),
    myenergy.notify(text, jsonb),
    myenergy.notify_encrypted(text, text, text),
    myenergy.log_customer_event(text, myenergy.customers, myenergy.customers),
    myenergy.log_payment_event(text, myenergy.payments, myenergy.payments),
    myenergy.log_postgres_notification(text, text, text),
    myenergy.get_contract_terms_for_esco(text),
    myenergy.solar_credit_tariff_by_esco(uuid)
    TO PUBLIC;

-- Explicit anon grants that existed before 0033.
GRANT EXECUTE ON FUNCTION
    myenergy.auth_user_id_for_customer(text),
    myenergy.monthly_solar_credits_unapplied(text)
    TO anon;

-- 2. Sequences -----------------------------------------------------------------
GRANT USAGE, UPDATE ON SEQUENCE myenergy.account_number_seq TO anon;

-- 1. Tables --------------------------------------------------------------------
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.account_events TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.accounts TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.benchmark_tariffs TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.circuit_meter TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.circuits TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.contract_terms TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.contracts TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.customer_accounts TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.customer_invites TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.customer_tariffs TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.customers TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.escos TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.gifts TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.meters TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.microgrid_tariffs TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.monthly_costs TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.monthly_solar_credits TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.monthly_usage TO anon;
GRANT INSERT, UPDATE ON TABLE myenergy.payments TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.places TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.properties TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.regions TO anon;
GRANT INSERT, UPDATE ON TABLE myenergy.solar_installation TO anon;
GRANT INSERT, UPDATE ON TABLE myenergy.topups TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.topups_monthly_solar_credits TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.topups_payments TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.transaction_statuses TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.transactions TO anon;
GRANT DELETE, INSERT, REFERENCES, TRIGGER, TRUNCATE, UPDATE ON TABLE myenergy.wallets TO anon;

GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.account_events TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.accounts TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.benchmark_tariffs TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.circuit_meter TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.circuits TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.contract_terms TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.contract_terms_esco TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.contracts TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.customer_accounts TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.customer_invites TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.customer_tariffs TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.customers TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.escos TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.gifts TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.meters TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.microgrid_tariffs TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.monthly_costs TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.monthly_solar_credits TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.monthly_usage TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.places TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.properties TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.regions TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.topups_monthly_solar_credits TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.topups_payments TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.transaction_statuses TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.transactions TO authenticated;
GRANT REFERENCES, TRIGGER, TRUNCATE ON TABLE myenergy.wallets TO authenticated;


COMMIT;
