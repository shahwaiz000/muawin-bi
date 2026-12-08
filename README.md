# Muawin BI Project

A lending analytics project built with PostgreSQL, Python and Power BI. It answers 43 business questions in SQL and shows the main results in a 7-page Power BI report.

> **Dataset simulated for confidentiality.** All loans, shops and amounts are generated. They are modelled on how a B2B buy-now-pay-later lender works, not copied from one.

![Overview page](images/overview.png)

## The business

Muawin (Cashew Financial Services Ltd) was a B2B buy-now-pay-later lender in Lahore. It gave small shops short-term loans to buy stock. Shops came through partner companies such as marketplaces and distributors, and they paid the loan back in instalments over 30, 60 or 90 days.

The company wanted to grow, but it also needed shops to pay back on time. Managers wanted answers to questions like these:

- How fast is lending growing, and in which products, sectors, cities and partners?
- Are shops paying on time, and is the collections team doing its job?
- How much of the loan book is late (PAR30)? Do the risk grades A to D really show who will not pay?
- Is the company making a profit after costs and bad loans? How does it compare with the budget?
- How fast are credit applications approved, and how many are approved?

The SQL answers 43 questions like these, grouped by who would ask them: CEO, CFO, Head of Collections, Head of Credit, Head of Sales and Operations.

The data covers 2023 and 2024, in PKR, up to 31 December 2024. It has 17,574 loans to 3,000 shops through 12 partners, across 3 products: Inventory Finance, Working Capital and Fleet Finance.

## Tools

- **PostgreSQL** to store, clean and analyse the data
- **Python** (pandas, numpy, psycopg2, openpyxl) to prepare the source tables and load them into PostgreSQL
- **SQL** with CTEs, window functions, CASE, views and a stored procedure
- **Power BI** (PBIP format) with a star schema and DAX measures

## How the data flows

```
Python script  ──►  raw tables     (never changed)
                         │
                    cleaning SQL
                         ▼
                    clean tables   (mistakes fixed, every fix logged)
                         │
                    analysis SQL + BI views
                         ▼
                    bi tables      (star schema for Power BI)
                         │
                         ▼
                    Power BI report (7 pages)
```

The raw tables are never changed. The cleaning script makes a separate set of clean tables, and it writes every fix into a log table, so you can always see what was changed and why.

The bi tables follow a star schema. There are 5 lookup tables (date, shop, partner, department, employee) and 8 fact tables (loans, instalments, payments, collection calls and visits, applications, expenses, budget, and a month-end snapshot). The snapshot saves the state of the loan book at the end of every month, because PAR30 by month needs that history.

![Data model](images/data_model.png)

## Data cleaning

| Table | Problem | Rows | Fix |
|---|---|---|---|
| Shops | same shop added twice with a new ID | 60 | removed the copy, kept the first ID |
| Shops | city spelled in different ways | 109 | changed to one standard name |
| Shops | sector missing | 37 | filled from the shop name or partner, otherwise "Unknown" |
| Shops | phone number missing | 55 | left blank and marked for the sales team |
| Loans | amount with an extra zero | 6 | used the total from the instalment plan |
| Loans | fee does not match amount × rate | 175 | fee calculated again |
| Payments | payment of 0 (failed) | 10 | removed |
| Payments | same payment entered twice | 30 | kept one copy |
| Payments | reversal of a double payment | 15 | removed with the double payment |
| Payments | paid before the loan date | 15 | kept but marked, and left out of late-payment numbers |
| Payments | payment method spelled in different ways | 848 | changed to Bank Transfer, JazzCash, Easypaisa or Cash Collection |

## Report pages

Every page has the same filters: Year, City, Sector and Partner. Every main number is compared with last year. It shows green when it got better and red when it got worse.

| Page | What you see |
|---|---|
| **Overview** | main numbers, profit and loss, shop profile, lending this year vs last year, PAR30 by month, lending by sector and city |
| **Growth** | loans given, lending by month and product, average loan by sector, partner growth |
| **Collections** | how many instalments were paid on time or within 30 days, how shops paid, collections team work, partners |
| **Credit risk** | PAR30 by month (red above 2.5%), losses by risk grade, late money by product and by days late, sectors |
| **Finance** | income, costs, profit, cost-to-income, costs by type and department, budget vs actual |
| **Operations** | applications, approval rate, days to decide, why applications were rejected, approvals by city, call list |
| **Merchant** | one shop in detail: profile, loans and payments by quarter |

![Credit risk page](images/credit_risk.png)
![Collections page](images/collections.png)

## Key findings

- **Lending doubled in one year.** It went from PKR 2.07 billion in 2023 to PKR 4.18 billion in 2024 (+102%). Monthly loans went from 385 in January 2023 to 1,315 in December 2024.
- **The risk grades work.** Across 2023 and 2024, losses go up with each grade: 0.08% for A, 0.40% for B, 1.39% for C and 2.38% for D. Riskier shops pay higher fees, and the losses show why.
- **Eid is the biggest problem for collections.** Only 35.6% of instalments due around Eid were paid on time, compared with 90.6% on normal days. On-time payment dropped to 78.6% in April 2023, 82.1% in April 2024 and 76.9% in June 2024. All three are Eid months.
- **Fleet is the riskiest sector, mostly because of one partner.** Across both years, fleet shops paid 67.9% of instalments on time, while grocery and pharmacy paid 91–93% on time. Shops from one fleet partner went from 6.8% of instalments paid 30+ days late in Q1 2024 to 24.0% in Q3 2024. Other partners stayed at 2–3%.
- **The loan book stayed healthy while it grew.** On 31 December 2024, PAR30 was 1.80% of a PKR 672 million loan book, under the 2.5% warning line.

## Folders

```
muawin-bi/
├── README.md
├── .gitignore
├── sql/
│   ├── 01_create_tables.sql
│   ├── 03_data_cleaning.sql
│   ├── 04_analysis.sql
│   └── 05_bi_views.sql
├── python/
│   └── 02_prepare_source_data.py
├── powerbi/
│   ├── Muawin_BI.pbip
│   ├── Muawin_BI.Report/
│   └── Muawin_BI.SemanticModel/
└── images/
```

## How to run it

You need PostgreSQL, Python 3 and Power BI Desktop. The files are numbered in the order you run them.

1. Make an empty PostgreSQL database called `muawin_bi`.
2. Run `sql/01_create_tables.sql`.
3. Load the source tables:
   ```
   pip install pandas numpy psycopg2-binary openpyxl
   python python/02_prepare_source_data.py
   ```
   It asks for your PostgreSQL password. The password is not saved.
4. Run `sql/03_data_cleaning.sql`.
5. Run section 0 of `sql/04_analysis.sql`. You can run the other queries one by one.
6. Run `sql/05_bi_views.sql`.
7. Open `powerbi/Muawin_BI.pbip` in Power BI Desktop and click **Refresh**.

## Notes

Dataset simulated for confidentiality, modelled on Muawin's lending operations.
