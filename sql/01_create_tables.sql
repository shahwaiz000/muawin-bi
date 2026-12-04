-- Muawin Business Intelligence Project
-- 01_create_tables.sql
-- Creates the 14 tables for the project database (muawin_bi) in PostgreSQL.
--
-- Run order matters: a table can only link to a table that already exists.


-- calendar table, one row per day (2023-2024)
CREATE TABLE dim_date (
    date_key     INT PRIMARY KEY,
    full_date    DATE NOT NULL UNIQUE,
    day_name     VARCHAR(10),
    month_num    SMALLINT,
    month_name   VARCHAR(10),
    quarter      VARCHAR(2),
    year         SMALLINT,
    fiscal_year  VARCHAR(10),
    is_weekend   BOOLEAN,
    is_ramadan   BOOLEAN,
    is_eid       BOOLEAN
);

-- fill the calendar. Pakistan FY runs July to June, Sunday is the weekly off
INSERT INTO dim_date
SELECT
    TO_CHAR(d, 'YYYYMMDD')::INT,
    d,
    TRIM(TO_CHAR(d, 'Day')),
    EXTRACT(MONTH FROM d),
    TRIM(TO_CHAR(d, 'Month')),
    'Q' || EXTRACT(QUARTER FROM d),
    EXTRACT(YEAR FROM d),
    CASE WHEN EXTRACT(MONTH FROM d) >= 7
         THEN 'FY' || EXTRACT(YEAR FROM d)::INT || '-' || RIGHT((EXTRACT(YEAR FROM d)::INT + 1)::TEXT, 2)
         ELSE 'FY' || (EXTRACT(YEAR FROM d)::INT - 1) || '-' || RIGHT(EXTRACT(YEAR FROM d)::INT::TEXT, 2)
    END,
    EXTRACT(DOW FROM d) = 0,
    d BETWEEN '2023-03-24' AND '2023-04-21'
      OR d BETWEEN '2024-03-12' AND '2024-04-09',
    d BETWEEN '2023-04-22' AND '2023-04-24'
      OR d BETWEEN '2023-06-29' AND '2023-07-01'
      OR d BETWEEN '2024-04-10' AND '2024-04-12'
      OR d BETWEEN '2024-06-17' AND '2024-06-19'
FROM (
    SELECT generate_series('2023-01-01'::DATE, '2024-12-31'::DATE, INTERVAL '1 day')::DATE AS d
) AS days;


-- partner platforms that bring merchants to us
CREATE TABLE partners (
    partner_id      VARCHAR(10) PRIMARY KEY,
    partner_name    VARCHAR(100) NOT NULL,
    partner_type    VARCHAR(40),
    city            VARCHAR(50),
    start_date      DATE,
    commission_pct  NUMERIC(5,2),
    status          VARCHAR(20),
    created_at      TIMESTAMP DEFAULT NOW()
);

-- the businesses that borrow
CREATE TABLE merchants (
    merchant_id        VARCHAR(10) PRIMARY KEY,
    business_name      VARCHAR(150) NOT NULL,
    sector             VARCHAR(50),
    city               VARCHAR(50),
    area               VARCHAR(80),
    partner_id         VARCHAR(10) REFERENCES partners(partner_id),
    onboarding_date    DATE,
    phone              VARCHAR(20),
    est_monthly_sales  NUMERIC(14,2),
    risk_grade         CHAR(1),
    kyc_status         VARCHAR(20),
    status             VARCHAR(20),
    created_at         TIMESTAMP DEFAULT NOW()
);

-- one row per financed purchase
CREATE TABLE loans (
    loan_id            VARCHAR(12) PRIMARY KEY,
    merchant_id        VARCHAR(10) NOT NULL REFERENCES merchants(merchant_id),
    application_id     VARCHAR(12),
    product_type       VARCHAR(40),
    disbursement_date  DATE NOT NULL,
    principal_amount   NUMERIC(14,2) NOT NULL,
    fee_rate_pct       NUMERIC(5,2),
    fee_amount         NUMERIC(14,2),
    tenure_days        SMALLINT,
    installment_count  SMALLINT,
    maturity_date      DATE,
    loan_status        VARCHAR(20),
    approved_by        VARCHAR(10),
    created_at         TIMESTAMP DEFAULT NOW()
);

CREATE TABLE departments (
    department_id     VARCHAR(5) PRIMARY KEY,
    department_name   VARCHAR(50) NOT NULL,
    head_employee_id  VARCHAR(10),
    created_at        TIMESTAMP DEFAULT NOW()
);

CREATE TABLE employees (
    employee_id     VARCHAR(10) PRIMARY KEY,
    full_name       VARCHAR(100) NOT NULL,
    department_id   VARCHAR(5) REFERENCES departments(department_id),
    job_title       VARCHAR(60),
    city            VARCHAR(50),
    hire_date       DATE,
    monthly_salary  NUMERIC(12,2),
    status          VARCHAR(20),
    created_at      TIMESTAMP DEFAULT NOW()
);

-- every credit application, including rejected ones
CREATE TABLE credit_applications (
    application_id    VARCHAR(12) PRIMARY KEY,
    merchant_id       VARCHAR(10) NOT NULL REFERENCES merchants(merchant_id),
    application_date  DATE NOT NULL,
    requested_limit   NUMERIC(14,2),
    approved_limit    NUMERIC(14,2),
    decision          VARCHAR(20),
    rejection_reason  VARCHAR(100),
    decision_date     DATE,
    reviewed_by       VARCHAR(10) REFERENCES employees(employee_id),
    created_at        TIMESTAMP DEFAULT NOW()
);

-- limit history. effective_to is empty for the current limit
CREATE TABLE credit_limits (
    limit_id        VARCHAR(12) PRIMARY KEY,
    merchant_id     VARCHAR(10) NOT NULL REFERENCES merchants(merchant_id),
    application_id  VARCHAR(12) REFERENCES credit_applications(application_id),
    credit_limit    NUMERIC(14,2) NOT NULL,
    effective_from  DATE NOT NULL,
    effective_to    DATE,
    change_reason   VARCHAR(30),
    created_at      TIMESTAMP DEFAULT NOW()
);

-- what should come in
CREATE TABLE repayment_schedule (
    schedule_id     VARCHAR(12) PRIMARY KEY,
    loan_id         VARCHAR(12) NOT NULL REFERENCES loans(loan_id),
    installment_no  SMALLINT NOT NULL,
    due_date        DATE NOT NULL,
    principal_due   NUMERIC(14,2),
    fee_due         NUMERIC(14,2),
    total_due       NUMERIC(14,2),
    status          VARCHAR(20),
    created_at      TIMESTAMP DEFAULT NOW(),
    UNIQUE (loan_id, installment_no)
);

-- what actually came in
CREATE TABLE repayments (
    repayment_id    VARCHAR(12) PRIMARY KEY,
    loan_id         VARCHAR(12) NOT NULL REFERENCES loans(loan_id),
    schedule_id     VARCHAR(12) REFERENCES repayment_schedule(schedule_id),
    payment_date    DATE NOT NULL,
    amount_paid     NUMERIC(14,2) NOT NULL,
    payment_method  VARCHAR(30),
    days_late       SMALLINT,
    late_fee        NUMERIC(12,2) DEFAULT 0,
    collected_by    VARCHAR(10) REFERENCES employees(employee_id),
    created_at      TIMESTAMP DEFAULT NOW()
);

-- calls, visits and notices on late loans
CREATE TABLE collection_activities (
    activity_id      VARCHAR(12) PRIMARY KEY,
    loan_id          VARCHAR(12) NOT NULL REFERENCES loans(loan_id),
    activity_date    DATE NOT NULL,
    activity_type    VARCHAR(30),
    outcome          VARCHAR(30),
    promised_date    DATE,
    promised_amount  NUMERIC(14,2),
    agent_id         VARCHAR(10) REFERENCES employees(employee_id),
    created_at       TIMESTAMP DEFAULT NOW()
);

-- a loan can only be written off once
CREATE TABLE write_offs (
    write_off_id        VARCHAR(10) PRIMARY KEY,
    loan_id             VARCHAR(12) NOT NULL UNIQUE REFERENCES loans(loan_id),
    write_off_date      DATE NOT NULL,
    outstanding_amount  NUMERIC(14,2) NOT NULL,
    recovered_later     NUMERIC(14,2) DEFAULT 0,
    reason              VARCHAR(50),
    approved_by         VARCHAR(10) REFERENCES employees(employee_id),
    created_at          TIMESTAMP DEFAULT NOW()
);

CREATE TABLE operating_expenses (
    expense_id     VARCHAR(10) PRIMARY KEY,
    expense_month  DATE NOT NULL,
    department_id  VARCHAR(5) REFERENCES departments(department_id),
    category       VARCHAR(40),
    amount         NUMERIC(14,2) NOT NULL,
    description    VARCHAR(200),
    created_at     TIMESTAMP DEFAULT NOW()
);

-- monthly targets, loaded from the finance Excel file
CREATE TABLE budget (
    budget_id      VARCHAR(10) PRIMARY KEY,
    budget_month   DATE NOT NULL,
    department_id  VARCHAR(5) REFERENCES departments(department_id),
    metric         VARCHAR(40) NOT NULL,
    target_value   NUMERIC(16,2) NOT NULL,
    created_at     TIMESTAMP DEFAULT NOW(),
    UNIQUE (budget_month, department_id, metric)
);


-- links added after the tables they point to existed
ALTER TABLE loans
ADD CONSTRAINT fk_loans_application
FOREIGN KEY (application_id) REFERENCES credit_applications(application_id);

ALTER TABLE loans
ADD CONSTRAINT fk_loans_approved_by
FOREIGN KEY (approved_by) REFERENCES employees(employee_id);

ALTER TABLE departments
ADD CONSTRAINT fk_departments_head
FOREIGN KEY (head_employee_id) REFERENCES employees(employee_id);
