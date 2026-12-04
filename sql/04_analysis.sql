-- Muawin Business Intelligence Project
-- 04_analysis.sql
--
-- Business questions answered with SQL, grouped by who asked.
-- All queries read from the clean schema.
-- "Today" for the analysis is 31 Dec 2024 (the last day of data).
--
-- Run the helper view (section 0) once first, then any query on its own.


-- =====================================================================
-- 0. HELPER VIEW: one row per instalment with its payment status
-- Most collections and risk questions start from here, so we build it once.
-- =====================================================================

CREATE OR REPLACE VIEW clean.v_installments AS
WITH pay AS (
    SELECT r.schedule_id,
           SUM(r.amount_paid)                                                   AS paid_amount,
           SUM(r.amount_paid) FILTER (WHERE r.payment_date <= s.due_date + 3)   AS paid_on_time,
           SUM(r.amount_paid) FILTER (WHERE r.payment_date <= s.due_date + 30)  AS paid_within_30,
           MAX(r.payment_date)                                                  AS last_payment_date,
           SUM(r.late_fee)                                                      AS late_fees
    FROM clean.repayments r
    JOIN clean.repayment_schedule s ON s.schedule_id = r.schedule_id
    GROUP BY r.schedule_id
)
SELECT s.schedule_id,
       s.loan_id,
       l.merchant_id,
       m.sector,
       m.city,
       m.partner_id,
       m.risk_grade,
       l.product_type,
       l.disbursement_date,
       s.installment_no,
       s.due_date,
       s.principal_due,
       s.fee_due,
       s.total_due,
       COALESCE(p.paid_amount, 0)                                   AS paid_amount,
       COALESCE(p.paid_on_time, 0)                                  AS paid_on_time,
       COALESCE(p.paid_within_30, 0)                                AS paid_within_30,
       COALESCE(p.late_fees, 0)                                     AS late_fees,
       GREATEST(s.total_due - COALESCE(p.paid_amount, 0), 0)        AS outstanding,
       (COALESCE(p.paid_amount, 0) >= s.total_due - 1)              AS fully_paid,
       (w.loan_id IS NOT NULL)                                      AS written_off,
       CASE
           WHEN s.due_date >= DATE '2024-12-31' THEN 0
           WHEN COALESCE(p.paid_amount, 0) >= s.total_due - 1
               THEN GREATEST(p.last_payment_date - s.due_date, 0)
           ELSE DATE '2024-12-31' - s.due_date
       END                                                          AS days_past_due,
       (s.due_date < DATE '2024-12-31'
        AND COALESCE(p.paid_amount, 0) < s.total_due - 1)           AS overdue_now
FROM clean.repayment_schedule s
JOIN clean.loans l       ON l.loan_id = s.loan_id
JOIN clean.merchants m   ON m.merchant_id = l.merchant_id
LEFT JOIN pay p          ON p.schedule_id = s.schedule_id
LEFT JOIN clean.write_offs w ON w.loan_id = s.loan_id;


-- =====================================================================
-- 1. PORTFOLIO OVERVIEW  (asked by: CEO)
-- =====================================================================

-- Q1. headline numbers for the two years
SELECT COUNT(*)                                  AS total_loans,
       COUNT(DISTINCT merchant_id)               AS merchants_who_borrowed,
       SUM(principal_amount)                     AS total_lent,
       SUM(fee_amount)                           AS total_fees,
       ROUND(AVG(principal_amount), 0)           AS avg_loan,
       ROUND(AVG(tenure_days), 0)                AS avg_tenure_days
FROM clean.loans;

-- Q2. lending by year
SELECT EXTRACT(YEAR FROM disbursement_date)::INT AS year,
       COUNT(*)                                  AS loans,
       SUM(principal_amount)                     AS total_lent,
       SUM(fee_amount)                           AS total_fees,
       ROUND(AVG(principal_amount), 0)           AS avg_loan
FROM clean.loans
GROUP BY year
ORDER BY year;

-- Q3. the loan book today: money still out with merchants (31 Dec 2024)
SELECT COUNT(DISTINCT loan_id)                   AS open_loans,
       COUNT(DISTINCT merchant_id)               AS merchants_with_open_loans,
       ROUND(SUM(outstanding), 0)                AS total_outstanding,
       ROUND(SUM(outstanding) FILTER (WHERE overdue_now), 0) AS of_which_overdue
FROM clean.v_installments
WHERE outstanding > 1
  AND NOT written_off;

-- Q4. lending by product
SELECT product_type,
       COUNT(*)                                  AS loans,
       SUM(principal_amount)                     AS total_lent,
       ROUND(100.0 * SUM(principal_amount) / SUM(SUM(principal_amount)) OVER (), 1) AS pct_of_lending,
       ROUND(AVG(principal_amount), 0)           AS avg_loan
FROM clean.loans
GROUP BY product_type
ORDER BY total_lent DESC;

-- Q5. lending by sector
SELECT m.sector,
       COUNT(*)                                  AS loans,
       SUM(l.principal_amount)                   AS total_lent,
       ROUND(100.0 * SUM(l.principal_amount) / SUM(SUM(l.principal_amount)) OVER (), 1) AS pct_of_lending,
       ROUND(AVG(l.principal_amount), 0)         AS avg_loan
FROM clean.loans l
JOIN clean.merchants m ON m.merchant_id = l.merchant_id
GROUP BY m.sector
ORDER BY total_lent DESC;

-- Q6. lending by city
SELECT m.city,
       COUNT(DISTINCT m.merchant_id)             AS merchants,
       COUNT(*)                                  AS loans,
       SUM(l.principal_amount)                   AS total_lent,
       ROUND(AVG(l.principal_amount), 0)         AS avg_loan
FROM clean.loans l
JOIN clean.merchants m ON m.merchant_id = l.merchant_id
GROUP BY m.city
ORDER BY total_lent DESC;

-- Q7. top 10 merchants by total borrowed
SELECT m.merchant_id,
       m.business_name,
       m.sector,
       m.city,
       COUNT(*)                                  AS loans,
       SUM(l.principal_amount)                   AS total_borrowed
FROM clean.loans l
JOIN clean.merchants m ON m.merchant_id = l.merchant_id
GROUP BY m.merchant_id, m.business_name, m.sector, m.city
ORDER BY total_borrowed DESC
LIMIT 10;


-- =====================================================================
-- 2. GROWTH  (asked by: CFO)
-- =====================================================================

-- Q8. monthly lending
SELECT DATE_TRUNC('month', disbursement_date)::DATE AS month,
       COUNT(*)                                  AS loans,
       SUM(principal_amount)                     AS total_lent
FROM clean.loans
GROUP BY month
ORDER BY month;

-- Q9. month-over-month growth
WITH monthly AS (
    SELECT DATE_TRUNC('month', disbursement_date)::DATE AS month,
           SUM(principal_amount) AS total_lent
    FROM clean.loans
    GROUP BY month
)
SELECT month,
       total_lent,
       LAG(total_lent) OVER (ORDER BY month)     AS previous_month,
       ROUND(100.0 * (total_lent - LAG(total_lent) OVER (ORDER BY month))
             / LAG(total_lent) OVER (ORDER BY month), 1) AS mom_growth_pct
FROM monthly
ORDER BY month;

-- Q10. year-over-year: each month of 2024 against the same month of 2023
SELECT EXTRACT(MONTH FROM disbursement_date)::INT AS month_no,
       TO_CHAR(MIN(disbursement_date), 'Mon')    AS month,
       SUM(principal_amount) FILTER (WHERE EXTRACT(YEAR FROM disbursement_date) = 2023) AS lent_2023,
       SUM(principal_amount) FILTER (WHERE EXTRACT(YEAR FROM disbursement_date) = 2024) AS lent_2024,
       ROUND(100.0 * (SUM(principal_amount) FILTER (WHERE EXTRACT(YEAR FROM disbursement_date) = 2024)
                    - SUM(principal_amount) FILTER (WHERE EXTRACT(YEAR FROM disbursement_date) = 2023))
             / SUM(principal_amount) FILTER (WHERE EXTRACT(YEAR FROM disbursement_date) = 2023), 1) AS yoy_growth_pct
FROM clean.loans
GROUP BY month_no
ORDER BY month_no;

-- Q11. new merchants joining each month
SELECT DATE_TRUNC('month', onboarding_date)::DATE AS month,
       COUNT(*)                                  AS new_merchants
FROM clean.merchants
WHERE onboarding_date >= DATE '2023-01-01'
GROUP BY month
ORDER BY month;

-- Q12. how often merchants come back for another loan
WITH per_merchant AS (
    SELECT merchant_id, COUNT(*) AS loans
    FROM clean.loans
    GROUP BY merchant_id
)
SELECT CASE
           WHEN loans = 1 THEN '1 loan'
           WHEN loans <= 5 THEN '2-5 loans'
           WHEN loans <= 10 THEN '6-10 loans'
           ELSE '11+ loans'
       END                                       AS borrowing_pattern,
       COUNT(*)                                  AS merchants,
       ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1) AS pct_of_merchants
FROM per_merchant
GROUP BY borrowing_pattern
ORDER BY MIN(loans);

-- Q13. quarterly lending and growth
WITH q AS (
    SELECT DATE_TRUNC('quarter', disbursement_date)::DATE AS quarter_start,
           COUNT(*) AS loans,
           SUM(principal_amount) AS total_lent
    FROM clean.loans
    GROUP BY quarter_start
)
SELECT TO_CHAR(quarter_start, 'YYYY "Q"Q')       AS quarter,
       loans,
       total_lent,
       ROUND(100.0 * (total_lent - LAG(total_lent) OVER (ORDER BY quarter_start))
             / LAG(total_lent) OVER (ORDER BY quarter_start), 1) AS qoq_growth_pct
FROM q
ORDER BY quarter_start;


-- =====================================================================
-- 3. COLLECTIONS  (asked by: Head of Collections)
-- =====================================================================

-- Q14. monthly collection rate: of what fell due, how much came in on time
-- and within 30 days (only months where 30 days have passed)
SELECT DATE_TRUNC('month', due_date)::DATE       AS due_month,
       ROUND(SUM(total_due), 0)                  AS amount_due,
       ROUND(100.0 * SUM(paid_on_time)   / SUM(total_due), 1) AS on_time_rate_pct,
       ROUND(100.0 * SUM(paid_within_30) / SUM(total_due), 1) AS collected_30d_pct
FROM clean.v_installments
WHERE due_date <= DATE '2024-12-01'
GROUP BY due_month
ORDER BY due_month;

-- Q15. how merchants pay
SELECT EXTRACT(YEAR FROM payment_date)::INT      AS year,
       payment_method,
       COUNT(*)                                  AS payments,
       ROUND(SUM(amount_paid), 0)                AS amount,
       ROUND(100.0 * SUM(amount_paid)
             / SUM(SUM(amount_paid)) OVER (PARTITION BY EXTRACT(YEAR FROM payment_date)), 1) AS pct_of_year
FROM clean.repayments
WHERE payment_date >= DATE '2023-01-01'
GROUP BY EXTRACT(YEAR FROM payment_date), payment_method
ORDER BY year, amount DESC;

-- Q16. collection agent performance in 2024
-- a promise counts as kept if a payment arrives by the promised date (+2 days grace)
WITH acts AS (
    SELECT a.activity_id, a.loan_id, a.agent_id, a.outcome,
           BOOL_OR(r.repayment_id IS NOT NULL) AS promise_kept
    FROM clean.collection_activities a
    LEFT JOIN clean.repayments r
           ON r.loan_id = a.loan_id
          AND r.payment_date BETWEEN a.activity_date AND a.promised_date + 2
    WHERE a.activity_date >= DATE '2024-01-01'
    GROUP BY a.activity_id, a.loan_id, a.agent_id, a.outcome
)
SELECT e.employee_id,
       e.full_name,
       e.job_title,
       COUNT(*)                                  AS activities,
       COUNT(DISTINCT acts.loan_id)              AS loans_worked,
       COUNT(*) FILTER (WHERE outcome = 'promise to pay')                     AS promises,
       ROUND(100.0 * COUNT(*) FILTER (WHERE outcome = 'promise to pay' AND promise_kept)
             / NULLIF(COUNT(*) FILTER (WHERE outcome = 'promise to pay'), 0), 1) AS promise_kept_pct
FROM acts
JOIN clean.employees e ON e.employee_id = acts.agent_id
GROUP BY e.employee_id, e.full_name, e.job_title
ORDER BY activities DESC;

-- Q17. what collection actions are used and what happens
SELECT activity_type,
       outcome,
       COUNT(*)                                  AS activities,
       ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY activity_type), 1) AS pct_within_type
FROM clean.collection_activities
GROUP BY activity_type, outcome
ORDER BY activity_type, activities DESC;

-- Q18. payment behaviour by sector (instalments already due)
SELECT sector,
       COUNT(*)                                  AS instalments,
       ROUND(100.0 * COUNT(*) FILTER (WHERE days_past_due <= 3)  / COUNT(*), 1) AS paid_on_time_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE days_past_due > 30)  / COUNT(*), 1) AS late_30_plus_pct,
       ROUND(AVG(days_past_due) FILTER (WHERE days_past_due > 3), 1)            AS avg_days_when_late
FROM clean.v_installments
WHERE due_date < DATE '2024-12-31'
GROUP BY sector
ORDER BY late_30_plus_pct DESC;

-- Q19. does Eid slow down repayments?
SELECT CASE
           WHEN EXISTS (SELECT 1 FROM clean.dim_date d
                        WHERE d.is_eid AND d.full_date BETWEEN i.due_date - 1 AND i.due_date + 2)
           THEN 'due around Eid'
           ELSE 'normal days'
       END                                       AS due_period,
       COUNT(*)                                  AS instalments,
       ROUND(100.0 * COUNT(*) FILTER (WHERE days_past_due <= 3) / COUNT(*), 1) AS paid_on_time_pct,
       ROUND(AVG(days_past_due), 1)              AS avg_days_late
FROM clean.v_installments i
WHERE due_date < DATE '2024-12-31'
GROUP BY due_period;


-- =====================================================================
-- 4. CREDIT RISK  (asked by: Head of Credit)
-- =====================================================================

-- Q20. overdue ageing buckets today
SELECT CASE
           WHEN days_past_due <= 30 THEN '1-30 days'
           WHEN days_past_due <= 60 THEN '31-60 days'
           WHEN days_past_due <= 90 THEN '61-90 days'
           ELSE '90+ days'
       END                                       AS overdue_bucket,
       COUNT(DISTINCT loan_id)                   AS loans,
       ROUND(SUM(outstanding), 0)                AS amount_overdue,
       ROUND(100.0 * SUM(outstanding) / SUM(SUM(outstanding)) OVER (), 1) AS pct_of_overdue
FROM clean.v_installments
WHERE overdue_now AND NOT written_off
GROUP BY overdue_bucket
ORDER BY MIN(days_past_due);

-- Q21. portfolio at risk (PAR30): share of the loan book on loans 30+ days late
WITH loan_book AS (
    SELECT loan_id,
           SUM(outstanding)                       AS outstanding,
           MAX(days_past_due) FILTER (WHERE overdue_now) AS max_dpd
    FROM clean.v_installments
    WHERE NOT written_off
    GROUP BY loan_id
    HAVING SUM(outstanding) > 1
)
SELECT ROUND(SUM(outstanding), 0)                                    AS loan_book,
       ROUND(SUM(outstanding) FILTER (WHERE max_dpd > 30), 0)        AS at_risk_30_plus,
       ROUND(100.0 * SUM(outstanding) FILTER (WHERE max_dpd > 30) / SUM(outstanding), 2) AS par30_pct,
       ROUND(100.0 * SUM(outstanding) FILTER (WHERE max_dpd > 90) / SUM(outstanding), 2) AS par90_pct
FROM loan_book;

-- Q22. overdue rate by sector (overdue money / money still out)
SELECT sector,
       ROUND(SUM(outstanding), 0)                                AS loan_book,
       ROUND(SUM(outstanding) FILTER (WHERE overdue_now), 0)     AS overdue,
       ROUND(100.0 * SUM(outstanding) FILTER (WHERE overdue_now) / SUM(outstanding), 1) AS overdue_rate_pct
FROM clean.v_installments
WHERE NOT written_off
  AND outstanding > 1
GROUP BY sector
ORDER BY overdue_rate_pct DESC;

-- Q23. risk by partner: overdue now and money written off
SELECT p.partner_id,
       p.partner_name,
       p.status,
       ROUND(SUM(i.outstanding) FILTER (WHERE NOT i.written_off), 0)                 AS loan_book,
       ROUND(SUM(i.outstanding) FILTER (WHERE i.overdue_now AND NOT i.written_off), 0) AS overdue,
       ROUND(100.0 * SUM(i.outstanding) FILTER (WHERE i.overdue_now AND NOT i.written_off)
             / NULLIF(SUM(i.outstanding) FILTER (WHERE NOT i.written_off), 0), 1)      AS overdue_rate_pct,
       ROUND(SUM(i.outstanding) FILTER (WHERE i.written_off), 0)                     AS written_off
FROM clean.v_installments i
JOIN clean.partners p ON p.partner_id = i.partner_id
GROUP BY p.partner_id, p.partner_name, p.status
ORDER BY overdue_rate_pct DESC NULLS LAST;

-- Q24. does our risk grade work? losses by grade
SELECT m.risk_grade,
       COUNT(DISTINCT l.loan_id)                 AS loans,
       SUM(l.principal_amount)                   AS total_lent,
       COUNT(w.loan_id)                          AS loans_written_off,
       COALESCE(SUM(w.outstanding_amount), 0)    AS written_off_amount,
       ROUND(100.0 * COALESCE(SUM(w.outstanding_amount), 0) / SUM(l.principal_amount), 2) AS loss_rate_pct
FROM clean.loans l
JOIN clean.merchants m ON m.merchant_id = l.merchant_id
LEFT JOIN clean.write_offs w ON w.loan_id = l.loan_id
GROUP BY m.risk_grade
ORDER BY m.risk_grade;

-- Q25. vintage analysis: how loans from each quarter turned out
WITH overdue AS (
    SELECT loan_id, SUM(outstanding) AS overdue_30_plus
    FROM clean.v_installments
    WHERE overdue_now AND days_past_due > 30 AND NOT written_off
    GROUP BY loan_id
),
loan_result AS (
    SELECT l.loan_id,
           DATE_TRUNC('quarter', l.disbursement_date)::DATE AS vintage,
           l.principal_amount,
           COALESCE(w.outstanding_amount, 0)                AS written_off,
           COALESCE(o.overdue_30_plus, 0)                   AS overdue_30_plus
    FROM clean.loans l
    LEFT JOIN clean.write_offs w ON w.loan_id = l.loan_id
    LEFT JOIN overdue o          ON o.loan_id = l.loan_id
)
SELECT TO_CHAR(vintage, 'YYYY "Q"Q')             AS vintage,
       COUNT(*)                                  AS loans,
       SUM(principal_amount)                     AS total_lent,
       ROUND(SUM(written_off), 0)                AS written_off,
       ROUND(SUM(overdue_30_plus), 0)            AS still_overdue_30_plus,
       ROUND(100.0 * (SUM(written_off) + SUM(overdue_30_plus)) / SUM(principal_amount), 2) AS bad_rate_pct
FROM loan_result
GROUP BY vintage
ORDER BY vintage;

-- Q26. monthly delinquency trend: share of money due each month that went 30+ days late
SELECT DATE_TRUNC('month', due_date)::DATE       AS due_month,
       ROUND(SUM(total_due), 0)                  AS amount_due,
       ROUND(100.0 * SUM(total_due) FILTER (WHERE days_past_due > 30) / SUM(total_due), 2) AS late_30_plus_pct
FROM clean.v_installments
WHERE due_date <= DATE '2024-11-30'
GROUP BY due_month
ORDER BY due_month;

-- Q27. roll rates: once a payment is late, how often does it get worse?
SELECT CASE WHEN due_date < DATE '2024-01-01' THEN '2023'
            WHEN due_date < DATE '2024-07-01' THEN '2024 H1'
            ELSE '2024 H2' END                   AS period,
       COUNT(*) FILTER (WHERE days_past_due >= 1)  AS late_1_plus,
       ROUND(100.0 * COUNT(*) FILTER (WHERE days_past_due > 30) / NULLIF(COUNT(*) FILTER (WHERE days_past_due >= 1), 0), 1) AS rolled_to_31_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE days_past_due > 60) / NULLIF(COUNT(*) FILTER (WHERE days_past_due > 30), 0), 1) AS rolled_to_61_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE days_past_due > 90) / NULLIF(COUNT(*) FILTER (WHERE days_past_due > 60), 0), 1) AS rolled_to_91_pct
FROM clean.v_installments
WHERE due_date <= DATE '2024-09-30'          -- give every instalment at least 90 days to play out
GROUP BY period
ORDER BY period;

-- Q28. write-offs by quarter and reason
SELECT TO_CHAR(DATE_TRUNC('quarter', write_off_date), 'YYYY "Q"Q') AS quarter,
       reason,
       COUNT(*)                                  AS loans,
       ROUND(SUM(outstanding_amount), 0)         AS written_off,
       ROUND(SUM(recovered_later), 0)            AS recovered,
       ROUND(SUM(outstanding_amount - recovered_later), 0) AS net_loss
FROM clean.write_offs
GROUP BY DATE_TRUNC('quarter', write_off_date), reason
ORDER BY DATE_TRUNC('quarter', write_off_date), written_off DESC;

-- Q29. Rahbar Fleet Services (P009) against other fleet partners, by quarter
SELECT TO_CHAR(DATE_TRUNC('quarter', i.due_date), 'YYYY "Q"Q') AS quarter,
       ROUND(100.0 * SUM(i.total_due) FILTER (WHERE i.partner_id = 'P009' AND i.days_past_due > 30)
             / NULLIF(SUM(i.total_due) FILTER (WHERE i.partner_id = 'P009'), 0), 1)  AS p009_late_30_pct,
       ROUND(100.0 * SUM(i.total_due) FILTER (WHERE i.partner_id = 'P010' AND i.days_past_due > 30)
             / NULLIF(SUM(i.total_due) FILTER (WHERE i.partner_id = 'P010'), 0), 1)  AS p010_late_30_pct,
       ROUND(100.0 * SUM(i.total_due) FILTER (WHERE i.partner_id NOT IN ('P009', 'P010') AND i.days_past_due > 30)
             / SUM(i.total_due) FILTER (WHERE i.partner_id NOT IN ('P009', 'P010')), 1) AS others_late_30_pct
FROM clean.v_installments i
WHERE i.due_date <= DATE '2024-11-30'
GROUP BY DATE_TRUNC('quarter', i.due_date)
ORDER BY DATE_TRUNC('quarter', i.due_date);


-- =====================================================================
-- 5. PARTNERS  (asked by: Head of Sales)
-- =====================================================================

-- Q30. partner scorecard
SELECT p.partner_id,
       p.partner_name,
       p.partner_type,
       COUNT(DISTINCT l.merchant_id)             AS borrowing_merchants,
       COUNT(l.loan_id)                          AS loans,
       SUM(l.principal_amount)                   AS total_lent,
       SUM(l.fee_amount)                         AS fee_income,
       ROUND(SUM(l.fee_amount) * p.commission_pct / 100, 0) AS commission_paid,
       ROUND(SUM(l.fee_amount) * (1 - p.commission_pct / 100), 0) AS fee_income_after_commission,
       COALESCE(SUM(w.outstanding_amount), 0)    AS written_off,
       ROUND(100.0 * COALESCE(SUM(w.outstanding_amount), 0) / SUM(l.principal_amount), 2) AS loss_rate_pct
FROM clean.partners p
JOIN clean.merchants m ON m.partner_id = p.partner_id
JOIN clean.loans l     ON l.merchant_id = m.merchant_id
LEFT JOIN clean.write_offs w ON w.loan_id = l.loan_id
GROUP BY p.partner_id, p.partner_name, p.partner_type, p.commission_pct
ORDER BY total_lent DESC;

-- Q31. partner profit after commission and losses
WITH s AS (
    SELECT p.partner_id, p.partner_name,
           SUM(l.fee_amount) * (1 - p.commission_pct / 100)  AS net_fee,
           COALESCE(SUM(w.outstanding_amount - w.recovered_later), 0) AS net_loss
    FROM clean.partners p
    JOIN clean.merchants m ON m.partner_id = p.partner_id
    JOIN clean.loans l     ON l.merchant_id = m.merchant_id
    LEFT JOIN clean.write_offs w ON w.loan_id = l.loan_id
    GROUP BY p.partner_id, p.partner_name, p.commission_pct
)
SELECT partner_id,
       partner_name,
       ROUND(net_fee, 0)                         AS fee_after_commission,
       ROUND(net_loss, 0)                        AS credit_losses,
       ROUND(net_fee - net_loss, 0)              AS contribution,
       ROUND(100.0 * net_loss / NULLIF(net_fee, 0), 1) AS losses_as_pct_of_fees
FROM s
ORDER BY contribution DESC;


-- =====================================================================
-- 6. OPERATIONS  (asked by: Head of Operations / Head of Credit)
-- =====================================================================

-- Q32. approval rate by quarter and risk grade
SELECT TO_CHAR(DATE_TRUNC('quarter', a.application_date), 'YYYY "Q"Q') AS quarter,
       m.risk_grade,
       COUNT(*)                                  AS decided,
       ROUND(100.0 * COUNT(*) FILTER (WHERE a.decision = 'approved') / COUNT(*), 1) AS approval_rate_pct
FROM clean.credit_applications a
JOIN clean.merchants m ON m.merchant_id = a.merchant_id
WHERE a.decision IN ('approved', 'rejected')
  AND a.application_date >= DATE '2023-01-01'
GROUP BY DATE_TRUNC('quarter', a.application_date), m.risk_grade
ORDER BY DATE_TRUNC('quarter', a.application_date), m.risk_grade;

-- Q33. how long a credit decision takes, by month
SELECT DATE_TRUNC('month', application_date)::DATE AS month,
       COUNT(*)                                  AS decided,
       ROUND(AVG(decision_date - application_date), 1) AS avg_days_to_decide,
       COUNT(*) FILTER (WHERE decision_date - application_date > 5) AS took_over_5_days
FROM clean.credit_applications
WHERE decision_date IS NOT NULL
  AND application_date >= DATE '2023-01-01'
GROUP BY month
ORDER BY month;

-- Q34. why applications get rejected
SELECT rejection_reason,
       COUNT(*)                                  AS rejections,
       ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1) AS pct
FROM clean.credit_applications
WHERE decision = 'rejected'
GROUP BY rejection_reason
ORDER BY rejections DESC;

-- Q35. credit officer workload in 2024
SELECT e.employee_id,
       e.full_name,
       e.status,
       (SELECT COUNT(*) FROM clean.credit_applications a
        WHERE a.reviewed_by = e.employee_id AND a.decision_date >= DATE '2024-01-01')       AS applications_reviewed,
       (SELECT COUNT(*) FROM clean.loans l
        WHERE l.approved_by = e.employee_id AND l.disbursement_date >= DATE '2024-01-01')   AS loans_approved,
       (SELECT ROUND(AVG(a.decision_date - a.application_date), 1) FROM clean.credit_applications a
        WHERE a.reviewed_by = e.employee_id AND a.decision_date >= DATE '2024-01-01')       AS avg_days_to_decide
FROM clean.employees e
WHERE e.job_title = 'Credit Officer'
ORDER BY loans_approved DESC;

-- Q36. credit limit changes by year
SELECT EXTRACT(YEAR FROM effective_from)::INT    AS year,
       change_reason,
       COUNT(*)                                  AS changes,
       ROUND(AVG(credit_limit), 0)               AS avg_new_limit
FROM clean.credit_limits
GROUP BY year, change_reason
ORDER BY year, change_reason;


-- =====================================================================
-- 7. FINANCE  (asked by: CFO)
-- note: cost of funding (interest the company pays on its own borrowing)
-- is not in the data, so profit here is operating profit before funding cost
-- =====================================================================

-- Q37. monthly income: fees on new loans + late fees collected
WITH fees AS (
    SELECT DATE_TRUNC('month', disbursement_date)::DATE AS month, SUM(fee_amount) AS fee_income
    FROM clean.loans GROUP BY 1
),
late AS (
    SELECT DATE_TRUNC('month', payment_date)::DATE AS month, SUM(late_fee) AS late_fee_income
    FROM clean.repayments WHERE payment_date >= DATE '2023-01-01' GROUP BY 1
)
SELECT f.month,
       ROUND(f.fee_income, 0)                    AS fee_income,
       ROUND(COALESCE(l.late_fee_income, 0), 0)  AS late_fee_income,
       ROUND(f.fee_income + COALESCE(l.late_fee_income, 0), 0) AS total_income
FROM fees f
LEFT JOIN late l ON l.month = f.month
ORDER BY f.month;

-- Q38. monthly operating expenses by department
SELECT x.expense_month                           AS month,
       ROUND(SUM(x.amount) FILTER (WHERE d.department_name = 'Credit'), 0)      AS credit,
       ROUND(SUM(x.amount) FILTER (WHERE d.department_name = 'Collections'), 0) AS collections,
       ROUND(SUM(x.amount) FILTER (WHERE d.department_name = 'Operations'), 0)  AS operations,
       ROUND(SUM(x.amount) FILTER (WHERE d.department_name = 'Finance'), 0)     AS finance,
       ROUND(SUM(x.amount) FILTER (WHERE d.department_name = 'Sales'), 0)       AS sales,
       ROUND(SUM(x.amount), 0)                   AS total_expenses
FROM clean.operating_expenses x
JOIN clean.departments d ON d.department_id = x.department_id
GROUP BY x.expense_month
ORDER BY x.expense_month;

-- Q39. monthly operating profit
WITH months AS (
    SELECT DISTINCT DATE_TRUNC('month', full_date)::DATE AS month FROM clean.dim_date
),
income AS (
    SELECT DATE_TRUNC('month', disbursement_date)::DATE AS month, SUM(fee_amount) AS amt
    FROM clean.loans GROUP BY 1
),
late AS (
    SELECT DATE_TRUNC('month', payment_date)::DATE AS month, SUM(late_fee) AS amt
    FROM clean.repayments GROUP BY 1
),
costs AS (
    SELECT expense_month AS month, SUM(amount) AS amt FROM clean.operating_expenses GROUP BY 1
),
losses AS (
    SELECT DATE_TRUNC('month', write_off_date)::DATE AS month, SUM(outstanding_amount - recovered_later) AS amt
    FROM clean.write_offs GROUP BY 1
)
SELECT m.month,
       ROUND(COALESCE(i.amt, 0) + COALESCE(lt.amt, 0), 0)            AS income,
       ROUND(COALESCE(c.amt, 0), 0)                                  AS operating_expenses,
       ROUND(COALESCE(lo.amt, 0), 0)                                 AS credit_losses,
       ROUND(COALESCE(i.amt, 0) + COALESCE(lt.amt, 0) - COALESCE(c.amt, 0) - COALESCE(lo.amt, 0), 0) AS operating_profit,
       ROUND(100.0 * (COALESCE(i.amt, 0) + COALESCE(lt.amt, 0) - COALESCE(c.amt, 0) - COALESCE(lo.amt, 0))
             / NULLIF(COALESCE(i.amt, 0) + COALESCE(lt.amt, 0), 0), 1) AS margin_pct
FROM months m
LEFT JOIN income i  ON i.month = m.month
LEFT JOIN late lt   ON lt.month = m.month
LEFT JOIN costs c   ON c.month = m.month
LEFT JOIN losses lo ON lo.month = m.month
ORDER BY m.month;

-- Q40. budget against actual, by month and metric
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
SELECT b.budget_month                            AS month,
       d.department_name,
       b.metric,
       b.target_value                            AS budget,
       ROUND(a.actual_value, 0)                  AS actual,
       ROUND(a.actual_value - b.target_value, 0) AS variance,
       ROUND(100.0 * (a.actual_value - b.target_value) / b.target_value, 1) AS variance_pct
FROM clean.budget b
JOIN clean.departments d ON d.department_id = b.department_id
LEFT JOIN actual a ON a.month = b.budget_month
                  AND a.department_id = b.department_id
                  AND a.metric = b.metric
ORDER BY b.metric, d.department_name, b.budget_month;

-- Q41. cost-to-income ratio by quarter (lower is better)
WITH q AS (
    SELECT DATE_TRUNC('quarter', full_date)::DATE AS quarter_start FROM clean.dim_date GROUP BY 1
)
SELECT TO_CHAR(q.quarter_start, 'YYYY "Q"Q')     AS quarter,
       ROUND(inc.amt, 0)                         AS income,
       ROUND(cost.amt, 0)                        AS operating_expenses,
       ROUND(100.0 * cost.amt / inc.amt, 1)      AS cost_to_income_pct
FROM q
JOIN (SELECT DATE_TRUNC('quarter', disbursement_date)::DATE AS qs, SUM(fee_amount) AS amt
      FROM clean.loans GROUP BY 1) inc ON inc.qs = q.quarter_start
JOIN (SELECT DATE_TRUNC('quarter', expense_month)::DATE AS qs, SUM(amount) AS amt
      FROM clean.operating_expenses GROUP BY 1) cost ON cost.qs = q.quarter_start
ORDER BY q.quarter_start;


-- =====================================================================
-- 8. ANOMALIES  (things worth a second look)
-- =====================================================================

-- Q42. months where lending jumped or dropped more than 15% against the month before,
-- with a note if the month had Ramadan or Eid
WITH monthly AS (
    SELECT DATE_TRUNC('month', disbursement_date)::DATE AS month, SUM(principal_amount) AS total_lent
    FROM clean.loans GROUP BY 1
),
flags AS (
    SELECT DATE_TRUNC('month', full_date)::DATE AS month,
           BOOL_OR(is_ramadan) AS has_ramadan,
           BOOL_OR(is_eid)     AS has_eid
    FROM clean.dim_date GROUP BY 1
),
growth AS (
    SELECT month, total_lent,
           ROUND(100.0 * (total_lent - LAG(total_lent) OVER (ORDER BY month))
                 / LAG(total_lent) OVER (ORDER BY month), 1) AS mom_pct
    FROM monthly
)
SELECT g.month,
       g.total_lent,
       g.mom_pct,
       CASE WHEN g.mom_pct > 0 THEN 'jump' ELSE 'drop' END AS movement,
       CONCAT_WS(', ', CASE WHEN f.has_ramadan THEN 'Ramadan' END,
                       CASE WHEN f.has_eid THEN 'Eid' END) AS calendar_note
FROM growth g
JOIN flags f ON f.month = g.month
WHERE ABS(g.mom_pct) > 15
ORDER BY g.month;

-- Q43. expense lines far above their usual level (more than 1.4x the category average)
WITH x AS (
    SELECT expense_month, department_id, category, amount,
           AVG(amount) OVER (PARTITION BY department_id, category) AS category_avg
    FROM clean.operating_expenses
)
SELECT x.expense_month,
       d.department_name,
       x.category,
       ROUND(x.amount, 0)                        AS amount,
       ROUND(x.category_avg, 0)                  AS usual_amount,
       ROUND(x.amount / x.category_avg, 2)       AS times_usual
FROM x
JOIN clean.departments d ON d.department_id = x.department_id
WHERE x.amount > 1.4 * x.category_avg
ORDER BY times_usual DESC;
