-- Muawin Business Intelligence Project
-- 05_bi_views.sql
--
-- Prepares the data for Power BI as a star schema in a new schema called "bi":
--   dim_ tables  = who / what / where / when  (used for filters and slicers)
--   fact_ tables = things that happened, with the numbers
-- Power BI connects only to the "bi" schema.
--
-- Needs 01-03 and the helper view from 04_analysis.sql (clean.v_installments) to exist.
-- Safe to run again.


-- speed: indexes for the joins Power BI and the snapshot use most
CREATE INDEX IF NOT EXISTS ix_clean_repayments_schedule ON clean.repayments (schedule_id);
CREATE INDEX IF NOT EXISTS ix_clean_repayments_loan     ON clean.repayments (loan_id);
CREATE INDEX IF NOT EXISTS ix_public_schedule_loan      ON public.repayment_schedule (loan_id);
CREATE INDEX IF NOT EXISTS ix_clean_loans_merchant      ON clean.loans (merchant_id);

DROP SCHEMA IF EXISTS bi CASCADE;
CREATE SCHEMA bi;


-- =====================================================================
-- DIMENSIONS
-- =====================================================================

CREATE VIEW bi.dim_date AS
SELECT date_key,
       full_date,
       day_name,
       month_num,
       month_name,
       LEFT(month_name, 3) || ' ' || year                    AS month_label,
       (year * 100 + month_num)                              AS month_sort,
       DATE_TRUNC('month', full_date)::DATE                  AS month_start,
       quarter,
       year || ' ' || quarter                                AS year_quarter,
       year,
       fiscal_year,
       is_weekend,
       is_ramadan,
       is_eid
FROM clean.dim_date;

CREATE VIEW bi.dim_partner AS
SELECT partner_id, partner_name, partner_type, city AS partner_city,
       start_date, commission_pct, status AS partner_status
FROM clean.partners;

CREATE VIEW bi.dim_merchant AS
SELECT m.merchant_id,
       m.business_name,
       m.sector,
       m.city,
       m.area,
       m.partner_id,
       p.partner_name,
       p.partner_type,
       m.onboarding_date,
       EXTRACT(YEAR FROM m.onboarding_date)::INT              AS onboarding_year,
       m.est_monthly_sales,
       CASE
           WHEN m.est_monthly_sales < 500000   THEN '1. Under 0.5M'
           WHEN m.est_monthly_sales < 2000000  THEN '2. 0.5M - 2M'
           WHEN m.est_monthly_sales < 5000000  THEN '3. 2M - 5M'
           ELSE '4. Over 5M'
       END                                                    AS sales_band,
       m.risk_grade,
       m.kyc_status,
       m.status AS merchant_status,
       m.has_phone
FROM clean.merchants m
LEFT JOIN clean.partners p ON p.partner_id = m.partner_id;

CREATE VIEW bi.dim_department AS
SELECT department_id, department_name FROM clean.departments;

CREATE VIEW bi.dim_employee AS
SELECT e.employee_id, e.full_name, e.job_title, e.department_id,
       d.department_name, e.city, e.hire_date, e.status AS employee_status
FROM clean.employees e
JOIN clean.departments d ON d.department_id = e.department_id;


-- =====================================================================
-- FACTS
-- =====================================================================

-- one row per loan, with how it is doing on 31 Dec 2024
CREATE VIEW bi.fact_loans AS
WITH loan_status AS (
    SELECT loan_id,
           SUM(outstanding) FILTER (WHERE NOT written_off)          AS outstanding,
           SUM(outstanding) FILTER (WHERE overdue_now AND NOT written_off) AS overdue_amount,
           MAX(days_past_due) FILTER (WHERE overdue_now)           AS days_past_due_now,
           MAX(days_past_due)                                       AS worst_days_late,
           SUM(late_fees)                                           AS late_fees
    FROM clean.v_installments
    GROUP BY loan_id
)
SELECT l.loan_id,
       l.merchant_id,
       m.partner_id,
       l.application_id,
       l.product_type,
       l.disbursement_date,
       TO_CHAR(l.disbursement_date, 'YYYYMMDD')::INT                AS disbursement_date_key,
       l.maturity_date,
       l.principal_amount,
       l.fee_rate_pct,
       l.fee_amount,
       l.tenure_days,
       l.installment_count,
       l.loan_status,
       l.approved_by,
       COALESCE(s.outstanding, 0)                                   AS outstanding,
       COALESCE(s.overdue_amount, 0)                                AS overdue_amount,
       COALESCE(s.days_past_due_now, 0)                             AS days_past_due_now,
       CASE
           WHEN w.loan_id IS NOT NULL          THEN '6. Written off'
           WHEN COALESCE(s.outstanding, 0) <= 1 THEN '0. Paid off'
           WHEN COALESCE(s.days_past_due_now, 0) = 0  THEN '1. Current'
           WHEN s.days_past_due_now <= 30      THEN '2. 1-30 days'
           WHEN s.days_past_due_now <= 60      THEN '3. 31-60 days'
           WHEN s.days_past_due_now <= 90      THEN '4. 61-90 days'
           ELSE '5. 90+ days'
       END                                                          AS dpd_bucket,
       COALESCE(s.worst_days_late, 0)                               AS worst_days_late,
       COALESCE(s.late_fees, 0)                                     AS late_fees,
       (w.loan_id IS NOT NULL)                                      AS is_written_off,
       w.write_off_date,
       COALESCE(w.outstanding_amount, 0)                            AS written_off_amount,
       COALESCE(w.recovered_later, 0)                               AS recovered_amount,
       l.was_corrected
FROM clean.loans l
JOIN clean.merchants m ON m.merchant_id = l.merchant_id
LEFT JOIN loan_status s ON s.loan_id = l.loan_id
LEFT JOIN clean.write_offs w ON w.loan_id = l.loan_id;

-- one row per instalment
CREATE VIEW bi.fact_installments AS
SELECT schedule_id,
       loan_id,
       merchant_id,
       partner_id,
       installment_no,
       due_date,
       TO_CHAR(due_date, 'YYYYMMDD')::INT                          AS due_date_key,
       principal_due,
       fee_due,
       total_due,
       paid_amount,
       paid_on_time,
       paid_within_30,
       outstanding,
       fully_paid,
       written_off,
       overdue_now,
       days_past_due,
       CASE
           WHEN due_date >= DATE '2024-12-31' THEN 'Not due yet'
           WHEN days_past_due <= 3   THEN 'On time'
           WHEN days_past_due <= 30  THEN '1-30 days late'
           WHEN days_past_due <= 60  THEN '31-60 days late'
           WHEN days_past_due <= 90  THEN '61-90 days late'
           ELSE '90+ days late'
       END                                                          AS payment_timing
FROM clean.v_installments;

-- one row per payment received
CREATE VIEW bi.fact_repayments AS
SELECT r.repayment_id,
       r.loan_id,
       l.merchant_id,
       r.schedule_id,
       r.payment_date,
       TO_CHAR(r.payment_date, 'YYYYMMDD')::INT                    AS payment_date_key,
       r.amount_paid,
       r.late_fee,
       r.payment_method,
       r.days_late,
       r.collected_by,
       r.date_issue
FROM clean.repayments r
JOIN clean.loans l ON l.loan_id = r.loan_id
WHERE r.payment_date >= DATE '2023-01-01';

-- one row per collection call, SMS, visit or notice
CREATE VIEW bi.fact_collections AS
SELECT a.activity_id,
       a.loan_id,
       l.merchant_id,
       a.activity_date,
       TO_CHAR(a.activity_date, 'YYYYMMDD')::INT                   AS activity_date_key,
       a.activity_type,
       a.outcome,
       a.promised_date,
       a.promised_amount,
       a.agent_id
FROM clean.collection_activities a
JOIN clean.loans l ON l.loan_id = a.loan_id;

-- one row per credit application (2023 onwards)
CREATE VIEW bi.fact_applications AS
SELECT application_id,
       merchant_id,
       application_date,
       TO_CHAR(application_date, 'YYYYMMDD')::INT                  AS application_date_key,
       requested_limit,
       approved_limit,
       decision,
       rejection_reason,
       decision_date,
       (decision_date - application_date)                           AS days_to_decide,
       reviewed_by
FROM clean.credit_applications
WHERE application_date >= DATE '2023-01-01';

-- one row per expense line
CREATE VIEW bi.fact_expenses AS
SELECT expense_id,
       expense_month,
       TO_CHAR(expense_month, 'YYYYMMDD')::INT                     AS month_date_key,
       department_id,
       category,
       amount,
       description
FROM clean.operating_expenses;

-- budget and actual side by side, one row per month, department and metric
CREATE VIEW bi.fact_budget_vs_actual AS
WITH actual AS (
    SELECT DATE_TRUNC('month', disbursement_date)::DATE AS month, 'D05' AS department_id,
           'disbursements' AS metric, SUM(principal_amount) AS actual_value
    FROM clean.loans GROUP BY 1
    UNION ALL
    SELECT DATE_TRUNC('month', onboarding_date)::DATE, 'D05', 'new merchants', COUNT(*)
    FROM clean.merchants WHERE onboarding_date >= DATE '2023-01-01' GROUP BY 1
    UNION ALL
    SELECT DATE_TRUNC('month', payment_date)::DATE, 'D02', 'collections', SUM(amount_paid)
    FROM clean.repayments WHERE payment_date >= DATE '2023-01-01' GROUP BY 1
    UNION ALL
    SELECT expense_month, department_id, 'expenses', SUM(amount)
    FROM clean.operating_expenses GROUP BY 1, 2
)
SELECT b.budget_id,
       b.budget_month,
       TO_CHAR(b.budget_month, 'YYYYMMDD')::INT                    AS month_date_key,
       b.department_id,
       b.metric,
       b.target_value                                               AS budget_value,
       COALESCE(a.actual_value, 0)                                  AS actual_value
FROM clean.budget b
LEFT JOIN actual a ON a.month = b.budget_month
                  AND a.department_id = b.department_id
                  AND a.metric = b.metric;


-- =====================================================================
-- MONTH-END SNAPSHOT
-- What the loan book looked like at the end of every month:
-- how much was out, and how much was late in each bucket.
-- Built by a stored procedure so it can be refreshed with one line:
--     CALL bi.refresh_portfolio_snapshot();
-- =====================================================================

CREATE TABLE bi.portfolio_snapshot (
    month_end            DATE PRIMARY KEY,
    month_date_key       INT,
    open_loans           INT,
    outstanding          NUMERIC(16,2),
    current_amount       NUMERIC(16,2),
    dpd_1_30             NUMERIC(16,2),
    dpd_31_60            NUMERIC(16,2),
    dpd_61_90            NUMERIC(16,2),
    dpd_90_plus          NUMERIC(16,2),
    par30_amount         NUMERIC(16,2),
    par30_pct            NUMERIC(6,2),
    written_off_in_month NUMERIC(16,2),
    refreshed_at         TIMESTAMP DEFAULT NOW()
);

CREATE OR REPLACE PROCEDURE bi.refresh_portfolio_snapshot()
LANGUAGE plpgsql
AS $$
BEGIN
    TRUNCATE bi.portfolio_snapshot;

    INSERT INTO bi.portfolio_snapshot (month_end, month_date_key, open_loans, outstanding,
                                       current_amount, dpd_1_30, dpd_31_60, dpd_61_90, dpd_90_plus,
                                       par30_amount, par30_pct, written_off_in_month)
    WITH month_ends AS (
        SELECT (DATE_TRUNC('month', full_date) + INTERVAL '1 month - 1 day')::DATE AS month_end
        FROM clean.dim_date
        GROUP BY 1
    ),
    paid AS (                       -- how much of each instalment was paid by each month end
        SELECT me.month_end, r.schedule_id, SUM(r.amount_paid) AS paid
        FROM month_ends me
        JOIN clean.repayments r ON r.payment_date <= me.month_end
        GROUP BY me.month_end, r.schedule_id
    ),
    inst AS (                       -- every instalment still owed at each month end
        SELECT me.month_end, s.loan_id, s.due_date,
               s.total_due - COALESCE(p.paid, 0) AS owed
        FROM month_ends me
        JOIN clean.loans l               ON l.disbursement_date <= me.month_end
        JOIN clean.repayment_schedule s  ON s.loan_id = l.loan_id
        LEFT JOIN clean.write_offs w     ON w.loan_id = l.loan_id
        LEFT JOIN paid p                 ON p.month_end = me.month_end AND p.schedule_id = s.schedule_id
        WHERE (w.write_off_date IS NULL OR w.write_off_date > me.month_end)
          AND s.total_due - COALESCE(p.paid, 0) > 1
    ),
    loans_at_month AS (             -- worst lateness of each loan at each month end
        SELECT month_end, loan_id, SUM(owed) AS owed,
               COALESCE(MAX(month_end - due_date) FILTER (WHERE due_date < month_end), 0) AS dpd
        FROM inst
        GROUP BY month_end, loan_id
    ),
    by_bucket AS (
        SELECT month_end,
               SUM(owed) FILTER (WHERE due_date >= month_end)                            AS current_amount,
               SUM(owed) FILTER (WHERE month_end - due_date BETWEEN 1 AND 30)            AS dpd_1_30,
               SUM(owed) FILTER (WHERE month_end - due_date BETWEEN 31 AND 60)           AS dpd_31_60,
               SUM(owed) FILTER (WHERE month_end - due_date BETWEEN 61 AND 90)           AS dpd_61_90,
               SUM(owed) FILTER (WHERE month_end - due_date > 90)                        AS dpd_90_plus
        FROM inst
        GROUP BY month_end
    ),
    wo AS (
        SELECT (DATE_TRUNC('month', write_off_date) + INTERVAL '1 month - 1 day')::DATE AS month_end,
               SUM(outstanding_amount) AS written_off
        FROM clean.write_offs
        GROUP BY 1
    )
    SELECT la.month_end,
           TO_CHAR(la.month_end, 'YYYYMMDD')::INT,
           COUNT(*),
           ROUND(SUM(la.owed), 2),
           ROUND(COALESCE(MAX(b.current_amount), 0), 2),
           ROUND(COALESCE(MAX(b.dpd_1_30), 0), 2),
           ROUND(COALESCE(MAX(b.dpd_31_60), 0), 2),
           ROUND(COALESCE(MAX(b.dpd_61_90), 0), 2),
           ROUND(COALESCE(MAX(b.dpd_90_plus), 0), 2),
           ROUND(COALESCE(SUM(la.owed) FILTER (WHERE la.dpd > 30), 0), 2),
           ROUND(100.0 * COALESCE(SUM(la.owed) FILTER (WHERE la.dpd > 30), 0) / SUM(la.owed), 2),
           ROUND(COALESCE(MAX(wo.written_off), 0), 2)
    FROM loans_at_month la
    JOIN by_bucket b ON b.month_end = la.month_end
    LEFT JOIN wo     ON wo.month_end = la.month_end
    GROUP BY la.month_end;
END;
$$;

CALL bi.refresh_portfolio_snapshot();


-- =====================================================================
-- CHECK: row counts of everything Power BI will load
-- =====================================================================

SELECT 'dim_date' AS table_name, COUNT(*) AS rows FROM bi.dim_date
UNION ALL SELECT 'dim_partner', COUNT(*) FROM bi.dim_partner
UNION ALL SELECT 'dim_merchant', COUNT(*) FROM bi.dim_merchant
UNION ALL SELECT 'dim_department', COUNT(*) FROM bi.dim_department
UNION ALL SELECT 'dim_employee', COUNT(*) FROM bi.dim_employee
UNION ALL SELECT 'fact_loans', COUNT(*) FROM bi.fact_loans
UNION ALL SELECT 'fact_installments', COUNT(*) FROM bi.fact_installments
UNION ALL SELECT 'fact_repayments', COUNT(*) FROM bi.fact_repayments
UNION ALL SELECT 'fact_collections', COUNT(*) FROM bi.fact_collections
UNION ALL SELECT 'fact_applications', COUNT(*) FROM bi.fact_applications
UNION ALL SELECT 'fact_expenses', COUNT(*) FROM bi.fact_expenses
UNION ALL SELECT 'fact_budget_vs_actual', COUNT(*) FROM bi.fact_budget_vs_actual
UNION ALL SELECT 'portfolio_snapshot', COUNT(*) FROM bi.portfolio_snapshot;
