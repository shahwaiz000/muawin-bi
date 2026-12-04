-- Muawin Business Intelligence Project
-- 03_data_cleaning.sql
--
-- The tables in "public" are the raw data, exactly as loaded.
-- We never change raw data. Instead we build a second schema called "clean"
-- with fixed copies, and every report and dashboard reads from "clean".
--
-- Every problem we find and fix is written to clean.data_quality_log,
-- so anyone can see what was changed and why.
--
-- Safe to run again: it drops and creates the clean schema each time.


DROP SCHEMA IF EXISTS clean CASCADE;
CREATE SCHEMA clean;

CREATE TABLE clean.data_quality_log (
    check_no     SERIAL PRIMARY KEY,
    table_name   VARCHAR(40),
    issue        VARCHAR(120),
    rows_found   INT,
    action_taken VARCHAR(200),
    checked_at   TIMESTAMP DEFAULT NOW()
);


-- =====================================================================
-- 1. MERCHANTS
-- =====================================================================

-- 1a. find duplicate merchants
-- same business entered twice: same name (ignoring case and extra spaces),
-- same partner, same onboarding date and same phone. We keep the oldest ID.
CREATE TABLE clean.merchant_duplicates AS
WITH named AS (
    SELECT merchant_id,
           LOWER(REGEXP_REPLACE(TRIM(business_name), '\s+', ' ', 'g')) AS name_key,
           partner_id, onboarding_date, COALESCE(phone, 'none') AS phone_key
    FROM public.merchants
),
ranked AS (
    SELECT merchant_id,
           FIRST_VALUE(merchant_id) OVER (
               PARTITION BY name_key, partner_id, onboarding_date, phone_key
               ORDER BY merchant_id) AS keep_id,
           ROW_NUMBER() OVER (
               PARTITION BY name_key, partner_id, onboarding_date, phone_key
               ORDER BY merchant_id) AS rn
    FROM named
)
SELECT merchant_id AS duplicate_id, keep_id
FROM ranked
WHERE rn > 1;

INSERT INTO clean.data_quality_log (table_name, issue, rows_found, action_taken)
SELECT 'merchants', 'duplicate merchant records', COUNT(*),
       'removed; original merchant_id kept (list in clean.merchant_duplicates)'
FROM clean.merchant_duplicates;


-- 1b. log the city, sector and phone problems before fixing them
INSERT INTO clean.data_quality_log (table_name, issue, rows_found, action_taken)
SELECT 'merchants', 'city spelled differently (case, spaces, codes, typos)', COUNT(*),
       'mapped to one standard name per city'
FROM public.merchants
WHERE city NOT IN ('Lahore', 'Karachi', 'Faisalabad', 'Rawalpindi',
                   'Islamabad', 'Multan', 'Sahiwal', 'Bahawalpur');

INSERT INTO clean.data_quality_log (table_name, issue, rows_found, action_taken)
SELECT 'merchants', 'missing sector', COUNT(*),
       'filled from business name keywords, then partner type; otherwise Unknown'
FROM public.merchants
WHERE sector IS NULL
  AND merchant_id NOT IN (SELECT duplicate_id FROM clean.merchant_duplicates);

INSERT INTO clean.data_quality_log (table_name, issue, rows_found, action_taken)
SELECT 'merchants', 'missing phone number', COUNT(*),
       'kept as blank, flagged with has_phone = false for the sales team'
FROM public.merchants
WHERE phone IS NULL
  AND merchant_id NOT IN (SELECT duplicate_id FROM clean.merchant_duplicates);


-- 1c. build the clean merchants table
CREATE TABLE clean.merchants AS
SELECT
    m.merchant_id,
    REGEXP_REPLACE(TRIM(m.business_name), '\s+', ' ', 'g') AS business_name,

    CASE
        WHEN m.sector IS NOT NULL THEN m.sector
        WHEN m.business_name ILIKE ANY (ARRAY['%pharmacy%', '%medical%', '%medicos%', '%chemist%']) THEN 'Pharmacy'
        WHEN m.business_name ILIKE ANY (ARRAY['%electronics%', '%mobile%', '%electric%', '%appliances%']) THEN 'Electronics'
        WHEN m.business_name ILIKE ANY (ARRAY['%transport%', '%fleet%', '%rent a car%', '%logistics%']) THEN 'Fleet'
        WHEN m.business_name ILIKE ANY (ARRAY['%agri%', '%beej%', '%khad%', '%zarai%']) THEN 'Agri Inputs'
        WHEN m.business_name ILIKE ANY (ARRAY['%distributors%', '%enterprises%', '%trading co%']) THEN 'FMCG Distributor'
        WHEN m.business_name ILIKE ANY (ARRAY['%general store%', '%kiryana%', '%mart%', '%super store%']) THEN 'Grocery'
        WHEN p.partner_type = 'Pharma distributor' THEN 'Pharmacy'
        WHEN p.partner_type = 'Electronics wholesaler' THEN 'Electronics'
        WHEN p.partner_type = 'Fleet operator' THEN 'Fleet'
        WHEN p.partner_type = 'Agri platform' THEN 'Agri Inputs'
        WHEN p.partner_type = 'B2B marketplace' THEN 'Grocery'      -- "Traders" on a marketplace are grocery
        ELSE 'Unknown'
    END AS sector,
    (m.sector IS NULL) AS sector_was_filled,

    CASE
        WHEN LOWER(TRIM(m.city)) IN ('lahore', 'lahor', 'lhr') THEN 'Lahore'
        WHEN LOWER(TRIM(m.city)) IN ('karachi', 'karachii', 'khi') THEN 'Karachi'
        WHEN LOWER(TRIM(m.city)) IN ('faisalabad', 'faislabad', 'fsd') THEN 'Faisalabad'
        WHEN LOWER(TRIM(m.city)) IN ('rawalpindi', 'rawalpndi', 'rwp') THEN 'Rawalpindi'
        WHEN LOWER(TRIM(m.city)) IN ('islamabad', 'isb') THEN 'Islamabad'
        WHEN LOWER(TRIM(m.city)) IN ('multan', 'mux') THEN 'Multan'
        WHEN LOWER(TRIM(m.city)) = 'sahiwal' THEN 'Sahiwal'
        WHEN LOWER(TRIM(m.city)) = 'bahawalpur' THEN 'Bahawalpur'
        ELSE 'Unknown'
    END AS city,

    m.area,
    m.partner_id,
    m.onboarding_date,
    m.phone,
    (m.phone IS NOT NULL) AS has_phone,
    m.est_monthly_sales,
    m.risk_grade,
    m.kyc_status,
    m.status,
    m.created_at
FROM public.merchants m
LEFT JOIN public.partners p ON p.partner_id = m.partner_id
WHERE m.merchant_id NOT IN (SELECT duplicate_id FROM clean.merchant_duplicates);

ALTER TABLE clean.merchants ADD PRIMARY KEY (merchant_id);


-- =====================================================================
-- 2. LOANS
-- =====================================================================

-- 2a. principal typed with an extra zero:
-- the instalment schedule adds up to the real amount, so we trust the schedule
CREATE TEMP TABLE schedule_totals AS
SELECT loan_id, SUM(principal_due) AS schedule_principal
FROM public.repayment_schedule
GROUP BY loan_id;

INSERT INTO clean.data_quality_log (table_name, issue, rows_found, action_taken)
SELECT 'loans', 'principal does not match instalment schedule (extra zero typed)', COUNT(*),
       'principal replaced with the schedule total'
FROM public.loans l
JOIN schedule_totals s USING (loan_id)
WHERE ABS(l.principal_amount - s.schedule_principal) > 1;

-- 2b. fee amount does not match principal x fee rate
INSERT INTO clean.data_quality_log (table_name, issue, rows_found, action_taken)
SELECT 'loans', 'fee amount does not match principal x fee rate', COUNT(*),
       'fee recalculated as principal x fee_rate_pct / 100'
FROM public.loans l
JOIN schedule_totals s USING (loan_id)
WHERE ABS(l.fee_amount - ROUND(s.schedule_principal * l.fee_rate_pct / 100, 2)) > 1;

CREATE TABLE clean.loans AS
SELECT
    l.loan_id,
    l.merchant_id,
    l.application_id,
    l.product_type,
    l.disbursement_date,
    s.schedule_principal                                   AS principal_amount,
    l.fee_rate_pct,
    ROUND(s.schedule_principal * l.fee_rate_pct / 100, 2)  AS fee_amount,
    l.tenure_days,
    l.installment_count,
    l.maturity_date,
    l.loan_status,
    l.approved_by,
    (ABS(l.principal_amount - s.schedule_principal) > 1
     OR ABS(l.fee_amount - ROUND(s.schedule_principal * l.fee_rate_pct / 100, 2)) > 1) AS was_corrected,
    l.created_at
FROM public.loans l
JOIN schedule_totals s USING (loan_id);

ALTER TABLE clean.loans ADD PRIMARY KEY (loan_id);


-- =====================================================================
-- 3. REPAYMENTS
-- =====================================================================

-- 3a. log each problem first
INSERT INTO clean.data_quality_log (table_name, issue, rows_found, action_taken)
SELECT 'repayments', 'zero amount (failed transaction)', COUNT(*), 'removed'
FROM public.repayments WHERE amount_paid = 0;

INSERT INTO clean.data_quality_log (table_name, issue, rows_found, action_taken)
SELECT 'repayments', 'negative amount (reversal of a double posting)', COUNT(*),
       'removed together with the double-posted payment it reverses'
FROM public.repayments WHERE amount_paid < 0;

INSERT INTO clean.data_quality_log (table_name, issue, rows_found, action_taken)
SELECT 'repayments', 'same payment posted twice', COUNT(*) - COUNT(DISTINCT (loan_id, schedule_id, payment_date, amount_paid)),
       'kept one copy'
FROM public.repayments WHERE amount_paid > 0;

INSERT INTO clean.data_quality_log (table_name, issue, rows_found, action_taken)
SELECT 'repayments', 'payment dated before the loan was given', COUNT(*),
       'kept but flagged date_issue = true and excluded from late-payment analysis'
FROM public.repayments r
JOIN public.loans l USING (loan_id)
WHERE r.payment_date < l.disbursement_date;

INSERT INTO clean.data_quality_log (table_name, issue, rows_found, action_taken)
SELECT 'repayments', 'payment method spelled differently', COUNT(*),
       'mapped to Bank Transfer, JazzCash, Easypaisa or Cash Collection'
FROM public.repayments
WHERE payment_method NOT IN ('Bank Transfer', 'JazzCash', 'Easypaisa', 'Cash Collection');

-- 3b. build the clean repayments table
CREATE TABLE clean.repayments AS
WITH positive AS (
    SELECT r.*,
           ROW_NUMBER() OVER (
               PARTITION BY r.loan_id, r.schedule_id, r.payment_date, r.amount_paid
               ORDER BY r.repayment_id) AS copy_no
    FROM public.repayments r
    WHERE r.amount_paid > 0
)
SELECT
    p.repayment_id,
    p.loan_id,
    p.schedule_id,
    p.payment_date,
    p.amount_paid,
    CASE
        WHEN LOWER(REPLACE(p.payment_method, ' ', '')) IN ('jazzcash') THEN 'JazzCash'
        WHEN LOWER(REPLACE(p.payment_method, ' ', '')) IN ('easypaisa') THEN 'Easypaisa'
        WHEN LOWER(REPLACE(p.payment_method, ' ', '')) IN ('banktransfer', 'ibft') THEN 'Bank Transfer'
        WHEN LOWER(REPLACE(p.payment_method, ' ', '')) IN ('cash', 'cashcollection') THEN 'Cash Collection'
        ELSE 'Other'
    END AS payment_method,
    p.days_late,
    p.late_fee,
    p.collected_by,
    (p.payment_date < l.disbursement_date) AS date_issue,
    p.created_at
FROM positive p
JOIN public.loans l ON l.loan_id = p.loan_id
WHERE p.copy_no = 1;

ALTER TABLE clean.repayments ADD PRIMARY KEY (repayment_id);


-- =====================================================================
-- 4. TABLES WITH NO PROBLEMS
-- views, so the clean schema has the full model in one place
-- =====================================================================

CREATE VIEW clean.dim_date              AS SELECT * FROM public.dim_date;
CREATE VIEW clean.partners              AS SELECT * FROM public.partners;
CREATE VIEW clean.departments           AS SELECT * FROM public.departments;
CREATE VIEW clean.employees             AS SELECT * FROM public.employees;
CREATE VIEW clean.credit_applications   AS SELECT * FROM public.credit_applications;
CREATE VIEW clean.credit_limits         AS SELECT * FROM public.credit_limits;
CREATE VIEW clean.repayment_schedule    AS SELECT * FROM public.repayment_schedule;
CREATE VIEW clean.collection_activities AS SELECT * FROM public.collection_activities;
CREATE VIEW clean.write_offs            AS SELECT * FROM public.write_offs;
CREATE VIEW clean.operating_expenses    AS SELECT * FROM public.operating_expenses;
CREATE VIEW clean.budget                AS SELECT * FROM public.budget;


-- =====================================================================
-- 5. RESULT
-- =====================================================================

SELECT table_name, issue, rows_found, action_taken
FROM clean.data_quality_log
ORDER BY check_no;
