"""
Muawin BI Project - source data preparation

Prepares the source tables for the muawin_bi database
and loads them into PostgreSQL.

How to run (from the project folder):
    pip install pandas numpy psycopg2-binary openpyxl
    python python/02_prepare_source_data.py

Save CSV files only, without loading the database:
    python python/02_prepare_source_data.py --csv-only
"""

import argparse
import getpass
import io
import os
from datetime import date, datetime, time, timedelta

import numpy as np
import pandas as pd

SEED = 2024                      # same seed = same data every time you run it
rng = np.random.default_rng(SEED)

DATA_START = date(2023, 1, 1)
DATA_END = date(2024, 12, 31)
SNAPSHOT = DATA_END              # statuses are "as of" this day

EID_UL_FITR = [(date(2023, 4, 22), date(2023, 4, 24)), (date(2024, 4, 10), date(2024, 4, 12))]
EID_UL_ADHA = [(date(2023, 6, 29), date(2023, 7, 1)), (date(2024, 6, 17), date(2024, 6, 19))]
ALL_EID = EID_UL_FITR + EID_UL_ADHA

BAD_PARTNER = "P009"                         # partner with rising late payments
BAD_PARTNER_TROUBLE_FROM = date(2024, 6, 1)
BAD_PARTNER_PAUSED_ON = date(2024, 10, 1)

NEW_AGENTS_FROM = date(2024, 10, 1)          # extra collection agents, recovery shows from Q4
STRETCHED_FROM = date(2024, 6, 1)            # team stretched before new agents settle in

OUT_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "data")


# ---------------------------------------------------------------------------
# small helpers
# ---------------------------------------------------------------------------

def d(s):
    return date.fromisoformat(s)


def month_end(x):
    nxt = (x.replace(day=28) + timedelta(days=4)).replace(day=1)
    return nxt - timedelta(days=1)


def month_starts(first, last):
    out, cur = [], first.replace(day=1)
    while cur <= last:
        out.append(cur)
        cur = month_end(cur) + timedelta(days=1)
    return out


def random_day(a, b):
    return a + timedelta(days=int(rng.integers(0, (b - a).days + 1)))


def skip_sunday(x):
    return x + timedelta(days=1) if x.weekday() == 6 else x


def stamp(day, start_hour=9, end_hour=19):
    mins = int(rng.integers(0, (end_hour - start_hour) * 60))
    return datetime.combine(day, time(start_hour)) + timedelta(minutes=mins, seconds=int(rng.integers(0, 60)))


def pick(options, weights=None):
    if weights is None:
        return options[int(rng.integers(0, len(options)))]
    w = np.asarray(weights, dtype=float)
    return options[int(rng.choice(len(options), p=w / w.sum()))]


def round_to(x, step):
    return int(round(x / step) * step)


def near_eid(day, before=1, after=2):
    return any(s - timedelta(days=before) <= day <= e + timedelta(days=after) for s, e in ALL_EID)


def eid_end_for(day, before=1, after=2):
    for s, e in ALL_EID:
        if s - timedelta(days=before) <= day <= e + timedelta(days=after):
            return e
    return None


# ---------------------------------------------------------------------------
# reference lists
# ---------------------------------------------------------------------------

FIRST_M = ["Ahmed", "Ali", "Usman", "Bilal", "Hamza", "Hassan", "Hussain", "Imran", "Kashif", "Faisal",
           "Fahad", "Junaid", "Kamran", "Naveed", "Omer", "Rizwan", "Saad", "Shahid", "Tariq", "Waqas",
           "Zeeshan", "Adeel", "Asad", "Danish", "Haris", "Nadeem", "Salman", "Yasir", "Zubair", "Arslan",
           "Mudassar", "Shoaib", "Talha", "Umair", "Waleed"]
FIRST_F = ["Ayesha", "Fatima", "Hira", "Iqra", "Maryam", "Sana", "Sadia", "Zainab", "Amna", "Mahnoor",
           "Rabia", "Nida", "Saba", "Mehwish", "Kiran", "Areeba", "Hafsa", "Sidra"]
LAST = ["Khan", "Ahmed", "Malik", "Butt", "Chaudhry", "Qureshi", "Sheikh", "Raza", "Iqbal", "Akhtar",
        "Javed", "Aslam", "Shah", "Bhatti", "Gill", "Mirza", "Hashmi", "Rana", "Siddiqui", "Abbasi",
        "Zafar", "Anwar", "Yousaf", "Riaz", "Nawaz", "Saleem", "Haider"]

CITY_WEIGHTS = {"Lahore": 0.38, "Karachi": 0.24, "Faisalabad": 0.10, "Rawalpindi": 0.08,
                "Islamabad": 0.08, "Multan": 0.08, "Sahiwal": 0.02, "Bahawalpur": 0.02}
AGRI_CITIES = {"Multan": 0.35, "Faisalabad": 0.25, "Sahiwal": 0.2, "Bahawalpur": 0.2}

AREAS = {
    "Lahore": ["Gulberg", "Johar Town", "Shah Alam Market", "Model Town", "Township", "Ichra",
               "Anarkali", "Iqbal Town", "DHA", "Hall Road", "Samanabad", "Wapda Town"],
    "Karachi": ["Saddar", "Gulshan-e-Iqbal", "North Nazimabad", "Korangi", "Jodia Bazaar",
                "Tariq Road", "Orangi Town", "Landhi", "Clifton"],
    "Faisalabad": ["Ghanta Ghar", "D Ground", "Jinnah Colony", "Millat Town", "Madina Town"],
    "Rawalpindi": ["Raja Bazaar", "Saddar", "Satellite Town", "Chaklala"],
    "Islamabad": ["G-9 Markaz", "I-8 Markaz", "Blue Area", "F-10 Markaz", "G-11"],
    "Multan": ["Hussain Agahi", "Gulgasht", "Shah Rukn-e-Alam", "Cantt"],
    "Sahiwal": ["Farid Town", "High Street", "Civil Lines"],
    "Bahawalpur": ["Model Town A", "Satellite Town", "Farid Gate"],
}

NAME_PREFIXES = ["Al-Madina", "Bismillah", "Madni", "Al-Rehman", "Ghausia", "Hamza", "Faisal", "Bilal",
                 "Noor", "Al-Habib", "Sadiq", "Shah Jee", "Malik", "Chaudhry", "Usman", "Pak", "New",
                 "Royal", "City", "Star", "Friends", "Al-Noor", "Makkah", "Haji", "Ittefaq", "Rehmat",
                 "Barkat", "Zam Zam", "Shaheen", "Awan", "Punjab", "Lucky", "Saeed", "Khalid", "Rafiq",
                 "Afzal", "Subhan", "Al-Karim", "Gulshan", "Sabir", "Iqbal"]

# sales_median = typical monthly sales in PKR (loan size follows business size)
SECTORS = {
    "Grocery": dict(sales=900_000, limit=(50_000, 600_000), grades=[.35, .40, .20, .05],
                    late=0.8, default=0.8, borrow=1.2, tenures=([30, 60, 90], [.5, .35, .15]),
                    product="Inventory Finance",
                    suffix=["General Store", "Kiryana Store", "Mart", "Super Store", "Traders"]),
    "Pharmacy": dict(sales=1_200_000, limit=(50_000, 800_000), grades=[.40, .40, .15, .05],
                     late=0.7, default=0.7, borrow=1.0, tenures=([30, 60, 90], [.5, .35, .15]),
                     product="Inventory Finance",
                     suffix=["Medical Store", "Pharmacy", "Medicos", "Chemist"]),
    "Electronics": dict(sales=2_500_000, limit=(100_000, 2_000_000), grades=[.20, .40, .30, .10],
                        late=1.0, default=1.0, borrow=1.0, tenures=([30, 60, 90], [.3, .4, .3]),
                        product="Inventory Finance",
                        suffix=["Electronics", "Mobile Zone", "Electric Store", "Appliances"]),
    "FMCG Distributor": dict(sales=8_000_000, limit=(500_000, 5_000_000), grades=[.30, .40, .25, .05],
                             late=0.9, default=0.9, borrow=2.0, tenures=([30, 60, 90], [.4, .4, .2]),
                             product="Working Capital",
                             suffix=["Distributors", "Traders", "Enterprises", "Trading Co."]),
    "Fleet": dict(sales=1_500_000, limit=(100_000, 1_500_000), grades=[.10, .30, .40, .20],
                  late=1.6, default=1.8, borrow=1.3, tenures=([30, 60, 90], [.2, .4, .4]),
                  product="Fleet Finance",
                  suffix=["Transport", "Fleet Services", "Rent A Car", "Logistics"]),
    "Agri Inputs": dict(sales=2_000_000, limit=(100_000, 2_000_000), grades=[.20, .35, .30, .15],
                        late=1.2, default=1.1, borrow=0.8, tenures=([60, 90], [.3, .7]),
                        product="Working Capital",
                        suffix=["Agri Services", "Beej Store", "Khad Store", "Zarai Markaz"]),
}
GRADES = ["A", "B", "C", "D"]

PARTNERS = [
    # id, name, type, city, start_date, commission_pct (share of our fee), weight
    ("P001", "Bazaar Link", "B2B marketplace", "Lahore", "2021-05-01", 20.0, 0.16),
    ("P002", "DukaanPro", "B2B marketplace", "Karachi", "2021-09-01", 22.5, 0.12),
    ("P003", "Kiryana Hub", "B2B marketplace", "Lahore", "2022-02-01", 18.0, 0.10),
    ("P004", "Saffron FMCG Distributors", "FMCG distributor", "Faisalabad", "2021-11-01", 15.0, 0.08),
    ("P005", "Indus Trade Distribution", "FMCG distributor", "Karachi", "2023-06-01", 15.0, 0.07),
    ("P006", "MedSupply Connect", "Pharma distributor", "Lahore", "2022-04-01", 17.5, 0.09),
    ("P007", "Shifa Pharma Network", "Pharma distributor", "Rawalpindi", "2023-09-01", 17.5, 0.05),
    ("P008", "Hall Road Wholesale", "Electronics wholesaler", "Lahore", "2022-06-01", 20.0, 0.08),
    ("P009", "Rahbar Fleet Services", "Fleet operator", "Lahore", "2022-08-15", 25.0, 0.07),
    ("P010", "CityRide Fleet Partners", "Fleet operator", "Karachi", "2023-08-01", 25.0, 0.06),
    ("P011", "Fasal Connect", "Agri platform", "Multan", "2023-03-01", 20.0, 0.07),
    ("P012", "Haryali Agri Supply", "Agri platform", "Faisalabad", "2024-02-01", 20.0, 0.05),
]

PARTNER_SECTORS = {
    "B2B marketplace": (["Grocery", "Electronics", "Pharmacy"], [.65, .20, .15]),
    "FMCG distributor": (["FMCG Distributor", "Grocery"], [.35, .65]),
    "Pharma distributor": (["Pharmacy", "Grocery"], [.9, .1]),
    "Electronics wholesaler": (["Electronics"], [1]),
    "Fleet operator": (["Fleet"], [1]),
    "Agri platform": (["Agri Inputs"], [1]),
}

DEPARTMENTS = [("D01", "Credit"), ("D02", "Collections"), ("D03", "Operations"),
               ("D04", "Finance"), ("D05", "Sales")]

# dept, title, how many, hired between, salary range (PKR / month)
EMPLOYEE_PLAN = [
    ("D01", "Head of Credit", 1, ("2021-03-01", "2021-09-30"), (550_000, 650_000)),
    ("D02", "Head of Collections", 1, ("2021-06-01", "2022-01-31"), (450_000, 550_000)),
    ("D03", "Head of Operations", 1, ("2021-03-01", "2021-12-31"), (450_000, 550_000)),
    ("D04", "Head of Finance", 1, ("2021-03-01", "2021-08-31"), (550_000, 650_000)),
    ("D05", "Head of Sales & Partnerships", 1, ("2021-04-01", "2021-10-31"), (500_000, 600_000)),
    ("D01", "Credit Officer", 6, ("2022-01-01", "2022-12-31"), (110_000, 160_000)),
    ("D01", "Credit Officer", 3, ("2024-01-15", "2024-05-31"), (110_000, 150_000)),
    ("D02", "Collection Agent", 8, ("2022-03-01", "2022-12-31"), (55_000, 80_000)),
    ("D02", "Collection Agent", 4, ("2023-05-01", "2023-09-30"), (55_000, 80_000)),
    ("D02", "Collection Agent", 6, ("2024-07-01", "2024-08-31"), (60_000, 85_000)),   # extra agents for collections
    ("D02", "Field Recovery Officer", 3, ("2022-06-01", "2023-03-31"), (70_000, 95_000)),
    ("D03", "Operations Executive", 4, ("2022-01-01", "2023-06-30"), (70_000, 100_000)),
    ("D03", "Customer Support Officer", 3, ("2023-01-01", "2024-06-30"), (50_000, 70_000)),
    ("D04", "Finance Officer", 2, ("2022-01-01", "2023-03-31"), (90_000, 140_000)),
    ("D04", "Accountant", 2, ("2022-01-01", "2023-06-30"), (80_000, 120_000)),
    ("D04", "Treasury Officer", 1, ("2022-06-01", "2022-12-31"), (110_000, 140_000)),
    ("D05", "Sales Executive", 6, ("2022-06-01", "2022-12-31"), (70_000, 110_000)),
    ("D05", "Sales Executive", 5, ("2023-03-01", "2024-04-30"), (70_000, 110_000)),
    ("D05", "Partnership Manager", 2, ("2022-09-01", "2023-06-30"), (180_000, 250_000)),
]


# ---------------------------------------------------------------------------
# partners, departments, employees
# ---------------------------------------------------------------------------

def build_partners():
    rows = []
    for pid, name, ptype, city, start, comm, _w in PARTNERS:
        rows.append(dict(partner_id=pid, partner_name=name, partner_type=ptype, city=city,
                         start_date=d(start), commission_pct=comm,
                         status="paused" if pid == BAD_PARTNER else "active",
                         created_at=stamp(d(start) - timedelta(days=int(rng.integers(3, 20))))))
    return pd.DataFrame(rows)


def build_employees():
    rows, used, n = [], set(), 0
    for dept, title, count, (h1, h2), (s1, s2) in EMPLOYEE_PLAN:
        for _ in range(count):
            n += 1
            female = rng.random() < (0.35 if dept in ("D03", "D04") else 0.15)
            while True:
                name = f"{pick(FIRST_F if female else FIRST_M)} {pick(LAST)}"
                if name not in used:
                    used.add(name)
                    break
            if dept in ("D02", "D05") and not title.startswith("Head"):
                city = pick(["Lahore", "Karachi", "Faisalabad", "Multan"], [.55, .25, .1, .1])
            else:
                city = "Lahore"
            hire = skip_sunday(random_day(d(h1), d(h2)))
            rows.append(dict(employee_id=f"E{n:03d}", full_name=name, department_id=dept,
                             job_title=title, city=city, hire_date=hire,
                             monthly_salary=round_to(rng.uniform(s1, s2), 1000),
                             leave_date=None))

    # a few people resign during 2023-2024
    others = [r for r in rows if not r["job_title"].startswith("Head")]
    for i in rng.choice(len(others), size=7, replace=False):
        r = others[i]
        earliest = max(r["hire_date"] + timedelta(days=200), date(2023, 3, 1))
        if earliest < date(2024, 11, 30):
            r["leave_date"] = random_day(earliest, date(2024, 11, 30))

    for r in rows:
        r["status"] = "resigned" if r["leave_date"] else "active"
        r["created_at"] = stamp(r["hire_date"])
    return rows


def is_active(emp, day):
    return emp["hire_date"] <= day and (emp["leave_date"] is None or day < emp["leave_date"])


def staff_on(employees, day, titles):
    return [e for e in employees if e["job_title"] in titles and is_active(e, day)]


# ---------------------------------------------------------------------------
# merchants
# ---------------------------------------------------------------------------

def business_name(sector):
    prefix = pick(NAME_PREFIXES)
    if sector == "Fleet" and rng.random() < 0.4:
        prefix = pick(LAST)
    return f"{prefix} {pick(SECTORS[sector]['suffix'])}"


def build_merchants():
    partners = {p[0]: p for p in PARTNERS}
    # the business already had merchants before 2023 (founded 2020), then kept adding
    plan = []
    legacy = month_starts(date(2021, 6, 1), date(2022, 12, 1))
    w = np.linspace(0.6, 1.4, len(legacy))
    plan += list(zip(legacy, rng.multinomial(900, w / w.sum())))
    recent = month_starts(DATA_START, date(2024, 12, 1))
    w = np.linspace(1.0, 1.9, len(recent)) * rng.uniform(0.85, 1.15, len(recent))
    plan += list(zip(recent, rng.multinomial(2100, w / w.sum())))

    rows = []
    for m_start, count in plan:
        m_end = month_end(m_start)
        live = [p for p in PARTNERS if d(p[4]) <= m_end]
        for _ in range(count):
            p = pick(live, [x[6] for x in live])
            pid, _, ptype, pcity, pstart = p[0], p[1], p[2], p[3], d(p[4])
            onboard = skip_sunday(random_day(max(m_start, pstart), m_end))
            sector = pick(*PARTNER_SECTORS[ptype])
            if sector == "Agri Inputs":
                city = pick(list(AGRI_CITIES), list(AGRI_CITIES.values()))
            elif rng.random() < 0.6:
                city = pcity
            else:
                city = pick(list(CITY_WEIGHTS), list(CITY_WEIGHTS.values()))
            info = SECTORS[sector]
            sales = round_to(info["sales"] * np.exp(rng.normal(0, 0.45)), 10_000)
            rows.append(dict(business_name=business_name(sector), sector=sector, city=city,
                             area=pick(AREAS[city]), partner_id=pid, onboarding_date=onboard,
                             phone=f"03{rng.integers(0, 5)}{rng.integers(0, 10)}-{rng.integers(1_000_000, 9_999_999)}",
                             est_monthly_sales=sales, risk_grade=pick(GRADES, info["grades"]),
                             kyc_status="verified", status="active"))

    rows.sort(key=lambda r: r["onboarding_date"])
    for i, r in enumerate(rows, start=1):
        r["merchant_id"] = f"M{i:05d}"
        r["created_at"] = stamp(r["onboarding_date"])
    return rows


# ---------------------------------------------------------------------------
# credit applications and limits
# ---------------------------------------------------------------------------

APPROVAL_RATE = {"A": .95, "B": .88, "C": .70, "D": .45}
REJECT_REASONS = {
    "A": ["incomplete KYC", "business not verified"],
    "B": ["incomplete KYC", "business not verified", "low sales history"],
    "C": ["low sales history", "incomplete KYC", "high existing debt"],
    "D": ["bad credit history", "low sales history", "high existing debt", "incomplete KYC"],
}


def decision_lag(app_day):
    lag = 1 + int(rng.poisson(1.8))
    if date(2024, 4, 1) <= app_day <= date(2024, 6, 30):      # busy quarter, slower approvals
        lag += int(rng.poisson(2))
    return lag


def first_limit(m):
    lo, hi = SECTORS[m["sector"]]["limit"]
    raw = m["est_monthly_sales"] * rng.uniform(0.25, 0.45)
    return int(min(max(round_to(raw, 10_000), lo), hi))


def build_applications(merchants, employees):
    apps, limits = [], []
    officers_titles = {"Credit Officer", "Head of Credit"}

    def reviewer(day):
        pool = staff_on(employees, day, {"Credit Officer"}) or staff_on(employees, day, officers_titles)
        return pick(pool)["employee_id"]

    def add_app(m, app_day, requested, approve_prob):
        app = dict(merchant_id=m["merchant_id"], application_date=app_day,
                   requested_limit=requested, approved_limit=None, decision=None,
                   rejection_reason=None, decision_date=None, reviewed_by=None)
        if app_day > SNAPSHOT - timedelta(days=6):
            app["decision"] = "pending"
        else:
            dec_day = skip_sunday(app_day + timedelta(days=decision_lag(app_day)))
            app["decision_date"] = dec_day
            app["reviewed_by"] = reviewer(dec_day)
            if rng.random() < approve_prob:
                app["decision"] = "approved"
            else:
                app["decision"] = "rejected"
                app["rejection_reason"] = pick(REJECT_REASONS[m["risk_grade"]])
        apps.append(app)
        return app

    for m in merchants:
        m["approve_day"], m["limit"], m["inc_day"], m["inc_limit"] = None, 0, None, 0
        app_day = skip_sunday(m["onboarding_date"] + timedelta(days=int(rng.integers(0, 4))))
        lim = first_limit(m)
        requested = round_to(lim * rng.uniform(1.0, 1.8), 10_000)
        app = add_app(m, app_day, requested, APPROVAL_RATE[m["risk_grade"]])

        if app["decision"] == "rejected" and rng.random() < 0.25:
            retry = skip_sunday(app["decision_date"] + timedelta(days=int(rng.integers(60, 150))))
            if retry < SNAPSHOT:
                app = add_app(m, retry, requested, min(APPROVAL_RATE[m["risk_grade"]] + 0.15, 0.97))

        if app["decision"] == "approved":
            app["approved_limit"] = lim
            app["_change"] = "new"
            m["approve_day"], m["limit"] = app["decision_date"], lim
        elif app["decision"] == "rejected" and app["rejection_reason"] == "incomplete KYC":
            m["kyc_status"] = "pending"
        elif app["decision"] == "pending":
            m["kyc_status"] = "pending"

        if m["approve_day"] is None:
            m["status"] = "inactive"
            continue

        # good merchants ask for a bigger limit after a few months
        p_inc = {"A": .45, "B": .40, "C": .20, "D": .05}[m["risk_grade"]]
        if rng.random() < p_inc:
            inc_day = skip_sunday(m["approve_day"] + timedelta(days=int(rng.integers(120, 270))))
            if inc_day < SNAPSHOT - timedelta(days=10):
                hi = SECTORS[m["sector"]]["limit"][1]
                new_lim = int(min(round_to(m["limit"] * rng.uniform(1.25, 1.6), 10_000), hi * 1.3))
                inc = add_app(m, inc_day, round_to(new_lim * rng.uniform(1.0, 1.3), 10_000), 0.8)
                if inc["decision"] == "approved":
                    inc["approved_limit"] = new_lim
                    inc["_change"] = "increase"
                    m["inc_day"], m["inc_limit"] = inc["decision_date"], new_lim

    apps.sort(key=lambda a: (a["application_date"], a["merchant_id"]))
    for i, a in enumerate(apps, start=1):
        a["application_id"] = f"A{i:06d}"
        a["created_at"] = stamp(a["application_date"])

    for a in apps:
        if a.get("_change"):
            limits.append(dict(merchant_id=a["merchant_id"], application_id=a["application_id"],
                               credit_limit=a["approved_limit"], effective_from=a["decision_date"],
                               effective_to=None, change_reason=a["_change"]))
    return apps, limits


def current_limit(m, day):
    if m["inc_day"] is not None and day >= m["inc_day"]:
        return m["inc_limit"]
    return m["limit"]


# ---------------------------------------------------------------------------
# loans and repayments
# ---------------------------------------------------------------------------

LATE_BASE = {"A": .05, "B": .10, "C": .18, "D": .30}
DEFAULT_BASE = {"A": .003, "B": .008, "C": .02, "D": .05}
MONTHLY_FEE = {"A": 2.5, "B": 3.0, "C": 3.5, "D": 4.0}


def daily_intensity(day):
    t = (day - DATA_START).days / (DATA_END - DATA_START).days
    per_month = 400 * (1400 / 400) ** t           # volume grows over two years
    x = per_month / 30.4
    x *= {6: 0.12, 5: 0.9}.get(day.weekday(), 1.05)
    for s, _ in EID_UL_FITR:                        # more lending before Eid
        if s - timedelta(days=18) <= day < s:
            x *= 1.7
    for s, _ in EID_UL_ADHA:
        if s - timedelta(days=10) <= day < s:
            x *= 1.3
    if near_eid(day, before=0, after=0):
        x *= 0.15
    return x


def draw_days_late():
    r = rng.random()
    if r < 0.70:
        return int(rng.integers(1, 16))
    if r < 0.92:
        return int(rng.integers(16, 46))
    return int(rng.integers(46, 101))


def pay_method(days_late):
    opts = ["Bank Transfer", "JazzCash", "Easypaisa", "Cash Collection"]
    w = [.35, .25, .20, .20] if days_late <= 15 else [.25, .15, .15, .45]
    return pick(opts, w)


def simulate_loan(loan, m, employees):
    """Builds the instalment schedule and the payments for one loan."""
    n = loan["installment_count"]
    principal, fee = loan["principal_amount"], loan["fee_amount"]
    p_parts = [round(principal / n, 2)] * n
    f_parts = [round(fee / n, 2)] * n
    p_parts[-1] = round(principal - sum(p_parts[:-1]), 2)
    f_parts[-1] = round(fee - sum(f_parts[:-1]), 2)

    bad = m["partner_id"] == BAD_PARTNER
    sector = SECTORS[m["sector"]]
    p_def = DEFAULT_BASE[m["risk_grade"]] * sector["default"]
    if bad and loan["disbursement_date"] >= date(2024, 4, 1):    # this partner gets worse
        p_def *= 6
    default_from = int(rng.integers(1, n + 1)) if rng.random() < p_def else None

    schedule, payments = [], []
    for k in range(1, n + 1):
        due = loan["disbursement_date"] + timedelta(days=30 * k)
        total = round(p_parts[k - 1] + f_parts[k - 1], 2)
        sched = dict(loan_id=loan["loan_id"], installment_no=k, due_date=due,
                     principal_due=p_parts[k - 1], fee_due=f_parts[k - 1], total_due=total)
        schedule.append(sched)

        if default_from is not None and k >= default_from:
            if k == default_from and rng.random() < 0.35:             # pays a bit, then stops
                pay_day = due + timedelta(days=int(rng.integers(10, 41)))
                payments.append(dict(loan_id=loan["loan_id"], _k=k, payment_date=pay_day,
                                     amount_paid=round(total * rng.uniform(0.2, 0.6), -2),
                                     days_late=(pay_day - due).days))
            continue

        p_late = LATE_BASE[m["risk_grade"]] * sector["late"]
        if bad and due >= BAD_PARTNER_TROUBLE_FROM:
            p_late *= 2.5
        if STRETCHED_FROM <= due < NEW_AGENTS_FROM:
            p_late *= 1.15
        if due >= NEW_AGENTS_FROM:                                    # collections improve
            p_late *= 0.8

        if rng.random() < min(p_late, 0.9):
            late = draw_days_late()
            if due >= NEW_AGENTS_FROM:
                late = max(1, int(late * 0.65))
            pay_day = due + timedelta(days=late)
        else:
            early = int(rng.integers(0, 6))
            pay_day = max(due - timedelta(days=early), loan["disbursement_date"] + timedelta(days=1))

        eid_end = eid_end_for(due)                                    # repayments slow around Eid
        if eid_end is not None:
            pay_day = max(pay_day, eid_end + timedelta(days=int(rng.integers(2, 7))))

        days_late = max(0, (pay_day - due).days)
        if days_late > 3 and rng.random() < 0.10:                     # paid in two parts
            first_day = due + timedelta(days=int(rng.integers(1, max(2, days_late))))
            first_amt = round(total * rng.uniform(0.4, 0.7), -2)
            payments.append(dict(loan_id=loan["loan_id"], _k=k, payment_date=first_day,
                                 amount_paid=first_amt, days_late=max(0, (first_day - due).days)))
            payments.append(dict(loan_id=loan["loan_id"], _k=k, payment_date=pay_day,
                                 amount_paid=round(total - first_amt, 2), days_late=days_late))
        else:
            payments.append(dict(loan_id=loan["loan_id"], _k=k, payment_date=pay_day,
                                 amount_paid=total, days_late=days_late))

    for p in payments:
        p["payment_method"] = pay_method(p["days_late"])
        due_total = schedule[p["_k"] - 1]["total_due"]
        p["late_fee"] = 0.0 if p["days_late"] <= 3 else float(
            round(min(due_total * 0.05, due_total * 0.001 * p["days_late"] + 250), -1))
        p["collected_by"] = None
        if p["payment_method"] == "Cash Collection":
            pool = staff_on(employees, p["payment_date"], {"Field Recovery Officer", "Collection Agent"})
            p["collected_by"] = pick(pool)["employee_id"] if pool else None

    paid_off = None
    if default_from is None:
        paid_off = max(p["payment_date"] for p in payments)
    first_missed = schedule[default_from - 1]["due_date"] if default_from else None
    return schedule, payments, paid_off, first_missed


def build_loans(merchants, employees):
    idx = {m["merchant_id"]: i for i, m in enumerate(merchants)}
    approved = [m for m in merchants if m["approve_day"] is not None]
    open_loans = {m["merchant_id"]: [] for m in approved}          # (paid_off_day or None, principal)
    blocked_from = {}
    season_agri = {3: 1.6, 4: 1.6, 10: 1.8, 11: 1.8}

    loans, schedules, payments = [], [], []
    n_loan = 0
    day = DATA_START
    while day <= DATA_END:
        n_today = int(rng.poisson(daily_intensity(day)))
        if n_today:
            pool, weights, room = [], [], []
            for m in approved:
                if m["approve_day"] > day:
                    continue
                if blocked_from.get(m["merchant_id"], date.max) <= day:
                    continue
                if m["partner_id"] == BAD_PARTNER and day >= BAD_PARTNER_PAUSED_ON:
                    continue
                lst = open_loans[m["merchant_id"]]
                lst[:] = [x for x in lst if x[0] is None or x[0] > day]
                available = current_limit(m, day) - sum(x[1] for x in lst)
                if available < 25_000 or len(lst) >= 3:
                    continue
                w = SECTORS[m["sector"]]["borrow"] * {"A": 1.1, "B": 1.0, "C": 0.95, "D": 0.8}[m["risk_grade"]]
                if m["sector"] == "Agri Inputs":
                    w *= season_agri.get(day.month, 0.8)
                pool.append(m)
                weights.append(w)
                room.append(available)

            if pool:
                w = np.array(weights) / sum(weights)
                chosen = rng.choice(len(pool), size=min(n_today, len(pool)), replace=False, p=w)
                officers = staff_on(employees, day, {"Credit Officer"})
                for c in chosen:
                    m = pool[c]
                    n_loan += 1
                    lim = current_limit(m, day)
                    principal = round_to(min(room[c], lim * rng.uniform(0.35, 0.95)), 5_000)
                    principal = max(principal, 20_000)
                    tenures, tw = SECTORS[m["sector"]]["tenures"]
                    tenure = pick(tenures, tw)
                    monthly = MONTHLY_FEE[m["risk_grade"]] + pick([0, 0.25])
                    rate = round(monthly * tenure / 30, 2)
                    loan = dict(loan_id=f"L{n_loan:06d}", merchant_id=m["merchant_id"],
                                application_id=None, product_type=SECTORS[m["sector"]]["product"],
                                disbursement_date=day, principal_amount=float(principal),
                                fee_rate_pct=rate, fee_amount=round(principal * rate / 100, 2),
                                tenure_days=tenure, installment_count=tenure // 30,
                                maturity_date=day + timedelta(days=tenure),
                                approved_by=pick(officers)["employee_id"],
                                created_at=stamp(day), _partner=m["partner_id"])
                    sch, pays, paid_off, first_missed = simulate_loan(loan, m, employees)
                    loans.append(loan)
                    schedules.extend(sch)
                    payments.extend(pays)
                    open_loans[m["merchant_id"]].append((paid_off, principal))
                    if first_missed is not None:
                        blocked_from[m["merchant_id"]] = min(
                            blocked_from.get(m["merchant_id"], date.max), first_missed + timedelta(days=30))
        day += timedelta(days=1)

    return loans, schedules, payments


def link_loans_to_applications(loans, apps):
    """Each loan points at the merchant's latest approved application before the loan."""
    by_merchant = {}
    for a in apps:
        if a["decision"] == "approved":
            by_merchant.setdefault(a["merchant_id"], []).append(a)
    for loan in loans:
        best = None
        for a in by_merchant.get(loan["merchant_id"], []):
            if a["decision_date"] <= loan["disbursement_date"]:
                best = a
        loan["application_id"] = best["application_id"] if best else None


def finish_schedule_and_payments(loans, schedules, payments):
    """Drops anything after the snapshot day, then works out statuses and write-offs."""
    payments = [p for p in payments if p["payment_date"] <= SNAPSHOT]

    paid = {}
    last_pay = {}
    for p in payments:
        key = (p["loan_id"], p["_k"])
        paid[key] = paid.get(key, 0) + p["amount_paid"]
        last_pay[key] = max(last_pay.get(key, date.min), p["payment_date"])

    for s in schedules:
        key = (s["loan_id"], s["installment_no"])
        got = paid.get(key, 0)
        s["_paid"] = got
        s["_paid_date"] = last_pay[key] if got >= s["total_due"] - 0.5 else None
        if got >= s["total_due"] - 0.5:
            s["status"] = "paid"
        elif s["due_date"] > SNAPSHOT:
            s["status"] = "partial" if got > 0 else "upcoming"
        else:
            s["status"] = "partial" if got > 0 else "overdue"

    by_loan = {}
    for s in schedules:
        by_loan.setdefault(s["loan_id"], []).append(s)

    write_offs = []
    for loan in loans:
        rows = by_loan[loan["loan_id"]]
        unpaid = [s for s in rows if s["status"] in ("overdue", "partial") and s["due_date"] <= SNAPSHOT]
        loan["_write_off_date"] = None
        if unpaid:
            first_due = min(s["due_date"] for s in unpaid)
            wo_day = month_end(first_due + timedelta(days=120))
            if wo_day <= SNAPSHOT:
                outstanding = round(sum(s["total_due"] - s["_paid"] for s in rows), 2)
                loan["_write_off_date"] = wo_day
                write_offs.append(dict(loan_id=loan["loan_id"], write_off_date=wo_day,
                                       outstanding_amount=outstanding,
                                       recovered_later=round(outstanding * rng.uniform(0.05, 0.3), -2)
                                       if rng.random() < 0.25 else 0.0,
                                       reason=pick(["business closed", "unreachable", "dispute",
                                                    "owner moved city"], [.4, .35, .15, .1])))
        if loan["_write_off_date"]:
            loan["loan_status"] = "written_off"
        elif all(s["status"] == "paid" for s in rows):
            loan["loan_status"] = "closed"
        elif unpaid:
            loan["loan_status"] = "overdue"
        else:
            loan["loan_status"] = "active"
    return schedules, payments, write_offs


# ---------------------------------------------------------------------------
# collections activity
# ---------------------------------------------------------------------------

def build_collection_activities(loans, schedules, employees):
    wo = {l["loan_id"]: l["_write_off_date"] for l in loans}
    acts = []
    for s in schedules:
        due = s["due_date"]
        if due > SNAPSHOT - timedelta(days=3):
            continue
        end = s["_paid_date"]
        if end is not None and (end - due).days <= 3:
            continue
        stop = end or min(SNAPSHOT, wo[s["loan_id"]] or SNAPSHOT)
        day = due + timedelta(days=int(rng.integers(2, 5)))
        legal_sent = False
        count = 0
        while day <= stop and count < 12:
            dpd = (day - due).days
            if dpd < 15:
                kind = pick(["call", "SMS"], [.7, .3])
            elif dpd < 45:
                kind = pick(["call", "SMS", "field visit"], [.5, .15, .35])
            elif not legal_sent and dpd >= 60 and rng.random() < 0.5:
                kind, legal_sent = "legal notice", True
            else:
                kind = pick(["call", "field visit"], [.4, .6])

            titles = {"Field Recovery Officer"} if kind == "field visit" else {"Collection Agent"}
            pool = staff_on(employees, day, titles) or staff_on(employees, day, {"Collection Agent"})
            outcome = pick(["no answer", "promise to pay", "refused", "will call back"], [.35, .4, .1, .15])
            if kind in ("SMS", "legal notice"):
                outcome = "sent"
            act = dict(loan_id=s["loan_id"], activity_date=day, activity_type=kind, outcome=outcome,
                       promised_date=None, promised_amount=None,
                       agent_id=pick(pool)["employee_id"] if pool else None)
            if outcome == "promise to pay":
                act["promised_date"] = day + timedelta(days=int(rng.integers(3, 11)))
                act["promised_amount"] = round(max(s["total_due"] - s["_paid"], 0) * pick([1, 0.5]), -2)
            acts.append(act)
            count += 1
            day += timedelta(days=int(rng.integers(3, 8)))
        if end is not None and acts and acts[-1]["loan_id"] == s["loan_id"] and count:
            acts[-1]["outcome"] = "paid"
    acts.sort(key=lambda a: (a["activity_date"], a["loan_id"]))
    for i, a in enumerate(acts, start=1):
        a["activity_id"] = f"CA{i:06d}"
        a["created_at"] = stamp(a["activity_date"])
    return acts


# ---------------------------------------------------------------------------
# expenses and budget
# ---------------------------------------------------------------------------

def build_expenses(employees, loans, payments, acts, apps, merchants, partners):
    months = month_starts(DATA_START, DATA_END)
    loans_df = pd.DataFrame(loans)
    loans_df["month"] = pd.to_datetime(loans_df["disbursement_date"]).dt.to_period("M")
    pay_df = pd.DataFrame(payments)
    pay_df["month"] = pd.to_datetime(pay_df["payment_date"]).dt.to_period("M")
    act_df = pd.DataFrame(acts)
    act_df["month"] = pd.to_datetime(act_df["activity_date"]).dt.to_period("M")
    app_df = pd.DataFrame(apps)
    app_df["month"] = pd.to_datetime(app_df["application_date"]).dt.to_period("M")
    m_df = pd.DataFrame(merchants)
    m_df["month"] = pd.to_datetime(m_df["onboarding_date"]).dt.to_period("M")
    comm = dict(zip(partners["partner_id"], partners["commission_pct"]))

    rows = []

    def add(month, dept, cat, amount, desc):
        rows.append(dict(expense_month=month, department_id=dept, category=cat,
                         amount=round(amount, -2), description=desc))

    for m in months:
        per = pd.Period(m, "M")
        label = m.strftime("%b %Y")
        mid = m.replace(day=15)
        for dept, dname in DEPARTMENTS:
            staff = [e for e in employees if e["department_id"] == dept and is_active(e, mid)]
            pay = sum(e["monthly_salary"] / (1.12 if m.year == 2023 else 1.0) for e in staff)
            add(m, dept, "salaries", pay, f"{dname} salaries - {label}")

        n_apps = (app_df["month"] == per).sum()
        add(m, "D01", "credit bureau checks", n_apps * 350 * rng.uniform(0.95, 1.05),
            f"Bureau checks ({n_apps} applications) - {label}")

        a = act_df[act_df["month"] == per]
        visits = (a["activity_type"] == "field visit").sum()
        cash = ((pay_df["month"] == per) & (pay_df["payment_method"] == "Cash Collection")).sum()
        add(m, "D02", "field travel", visits * 1200 + cash * 400, f"Collections fuel and travel - {label}")
        add(m, "D02", "SMS and calls", len(a) * 25 + 15_000, f"Bulk SMS and call minutes - {label}")

        rent = 850_000 if m.year == 2023 else 950_000
        add(m, "D03", "rent", rent, f"Lahore office rent - {label}")
        util = 180_000 * (1.5 if m.month in (6, 7, 8) else 1.0) * rng.uniform(0.9, 1.1)
        add(m, "D03", "utilities", util, f"Electricity, internet, generator fuel - {label}")
        n_loans = (loans_df["month"] == per).sum()
        add(m, "D03", "software", 400_000 + n_loans * 60, f"Lending system and cloud - {label}")

        n_pay = (pay_df["month"] == per).sum()
        disb = loans_df.loc[loans_df["month"] == per, "principal_amount"].sum()
        add(m, "D04", "bank charges", n_pay * 30 + disb * 0.0005, f"Bank and wallet charges - {label}")
        if m.month in (3, 9):
            add(m, "D04", "audit and legal", rng.uniform(900_000, 1_400_000), f"Audit and legal fees - {label}")

        new_m = (m_df["month"] == per).sum()
        add(m, "D05", "marketing", 250_000 + new_m * 1_500 * rng.uniform(0.8, 1.2),
            f"Trade marketing and merchant events - {label}")
        month_loans = loans_df[loans_df["month"] == per]
        commission = (month_loans["fee_amount"] * month_loans["_partner"].map(comm) / 100).sum()
        add(m, "D05", "partner commission", commission, f"Partner fee share - {label}")

    for i, r in enumerate(rows, start=1):
        r["expense_id"] = f"X{i:05d}"
        r["created_at"] = stamp(month_end(r["expense_month"]) + timedelta(days=int(rng.integers(3, 9))))
    return rows


def build_budget(loans, schedules, merchants, expenses):
    months = month_starts(DATA_START, DATA_END)
    loans_df = pd.DataFrame(loans)
    loans_df["m"] = pd.to_datetime(loans_df["disbursement_date"]).dt.to_period("M")
    sch = pd.DataFrame(schedules)
    sch["m"] = pd.to_datetime(sch["due_date"]).dt.to_period("M")
    m_df = pd.DataFrame(merchants)
    m_df["m"] = pd.to_datetime(m_df["onboarding_date"]).dt.to_period("M")
    ex = pd.DataFrame(expenses)
    ex["m"] = pd.to_datetime(ex["expense_month"]).dt.to_period("M")
    periods = [pd.Period(m, "M") for m in months]

    def series(s):
        return s.reindex(periods, fill_value=0).astype(float)

    actual = {
        ("D05", "disbursements"): series(loans_df.groupby("m")["principal_amount"].sum()),
        ("D05", "new merchants"): series(m_df.groupby("m").size()),
        ("D02", "collections"): series(sch.groupby("m")["total_due"].sum()) * 0.97,
    }
    for dept, _ in DEPARTMENTS:
        actual[(dept, "expenses")] = series(ex[ex["department_id"] == dept].groupby("m")["amount"].sum())

    rows = []
    for (dept, metric), s in actual.items():
        smooth = s.rolling(3, center=True, min_periods=1).mean()
        for i, p in enumerate(periods):
            if metric == "expenses":
                factor = rng.uniform(0.93, 1.0)                 # costs run slightly over plan
            elif metric == "collections":
                factor = 1.0
            elif p.year == 2023:
                factor = rng.uniform(1.0, 1.08)
            else:                                               # the 2024 plan was too optimistic
                factor = (1.02 + 0.16 * (p.month - 1) / 11) * rng.uniform(0.97, 1.03)
            val = smooth.iloc[i] * factor
            val = round(val) if metric == "new merchants" else round_to(val, 10_000)
            rows.append(dict(budget_month=p.to_timestamp().date(), department_id=dept,
                             metric=metric, target_value=float(val)))
    for i, r in enumerate(rows, start=1):
        r["budget_id"] = f"B{i:04d}"
        plan_day = date(2022, 12, 15) if r["budget_month"].year == 2023 else date(2023, 12, 14)
        r["created_at"] = stamp(plan_day)
    return rows


# ---------------------------------------------------------------------------
# data quality issues (handled in 03_data_cleaning.sql)
# ---------------------------------------------------------------------------

CITY_VARIANTS = {
    "Lahore": ["lahore", "LHR", "Lahore ", "Lahor"],
    "Karachi": ["karachi", "KHI", "Karachii", "Karachi "],
    "Faisalabad": ["faisalabad", "FSD", "Faislabad"],
    "Rawalpindi": ["rawalpindi", "RWP", "Rawalpndi"],
    "Islamabad": ["islamabad", "ISB", "Islamabad "],
    "Multan": ["multan", "MUX", "Multan "],
    "Sahiwal": ["sahiwal", "Sahiwal "],
    "Bahawalpur": ["bahawalpur", "Bahawalpur "],
}
METHOD_VARIANTS = {
    "JazzCash": ["jazzcash", "Jazz Cash", "JAZZCASH"],
    "Easypaisa": ["easypaisa", "EasyPaisa", "Easy Paisa"],
    "Bank Transfer": ["bank transfer", "Bank transfer", "IBFT"],
    "Cash Collection": ["cash", "Cash", "cash collection"],
}


def add_quality_issues(merchants, loans, payments):
    log = []

    # 1) inconsistent city spellings
    n = 0
    for m in merchants:
        if rng.random() < 0.03:
            m["city"] = pick(CITY_VARIANTS[m["city"]])
            n += 1
    log.append(f"merchants: {n} city names spelled differently")

    # 2) missing phone and sector
    miss_phone = miss_sector = 0
    for m in merchants:
        if rng.random() < 0.02:
            m["phone"] = None
            miss_phone += 1
        if rng.random() < 0.01:
            m["sector"] = None
            miss_sector += 1
    log.append(f"merchants: {miss_phone} missing phones, {miss_sector} missing sectors")

    # 3) same merchant entered twice with a new ID
    dupes = []
    for i in rng.choice(len(merchants), size=60, replace=False):
        src = merchants[i]
        copy = dict(src)
        copy["business_name"] = pick([src["business_name"].upper(), src["business_name"].replace(" ", "  ", 1),
                                      src["business_name"] + " "])
        copy["kyc_status"], copy["status"] = "pending", "active"
        copy["created_at"] = stamp(src["onboarding_date"] + timedelta(days=int(rng.integers(5, 90))))
        dupes.append(copy)
    start = len(merchants)
    for j, c in enumerate(dupes, start=1):
        c["merchant_id"] = f"M{start + j:05d}"
    merchants.extend(dupes)
    log.append(f"merchants: {len(dupes)} duplicate merchants with new IDs")

    # 4) payment method typed differently
    n = 0
    for p in payments:
        if rng.random() < 0.03:
            p["payment_method"] = pick(METHOD_VARIANTS[p["payment_method"]])
            n += 1
    log.append(f"repayments: {n} payment methods in mixed spelling")

    # 5) fee amount does not match principal x rate
    for i in rng.choice(len(loans), size=int(len(loans) * 0.01), replace=False):
        loans[i]["fee_amount"] = round(loans[i]["fee_amount"] * pick([0.5, 1.5, 10, 0.1]), 2)
    log.append(f"loans: {int(len(loans) * 0.01)} fee amounts that don't match principal x rate")

    # 6) principal typed with an extra zero
    for i in rng.choice(len(loans), size=6, replace=False):
        loans[i]["principal_amount"] *= 10
    log.append("loans: 6 principal amounts with an extra zero")

    # 7) payment dated before the loan was given
    by_loan = {l["loan_id"]: l for l in loans}
    for i in rng.choice(len(payments), size=15, replace=False):
        loan = by_loan[payments[i]["loan_id"]]
        payments[i]["payment_date"] = loan["disbursement_date"] - timedelta(days=int(rng.integers(1, 21)))
    log.append("repayments: 15 payments dated before the loan")

    # 8) double-posted payments, some reversed, plus zero-amount failed entries
    extra = []
    for n_i, i in enumerate(rng.choice(len(payments), size=30, replace=False)):
        dup = dict(payments[i])
        extra.append(dup)
        if n_i < 15:
            rev = dict(dup)
            rev["amount_paid"] = -dup["amount_paid"]
            rev["late_fee"] = 0.0
            rev["payment_date"] = dup["payment_date"] + timedelta(days=int(rng.integers(1, 6)))
            extra.append(rev)
    for i in rng.choice(len(payments), size=10, replace=False):
        z = dict(payments[i])
        z["amount_paid"], z["late_fee"] = 0.0, 0.0
        extra.append(z)
    payments.extend(extra)
    log.append("repayments: 30 double-posted payments (15 reversed with a negative amount), 10 zero-amount entries")
    return log


# ---------------------------------------------------------------------------
# assemble, save, load
# ---------------------------------------------------------------------------

COLUMNS = {
    "partners": ["partner_id", "partner_name", "partner_type", "city", "start_date", "commission_pct",
                 "status", "created_at"],
    "departments": ["department_id", "department_name", "head_employee_id", "created_at"],
    "employees": ["employee_id", "full_name", "department_id", "job_title", "city", "hire_date",
                  "monthly_salary", "status", "created_at"],
    "merchants": ["merchant_id", "business_name", "sector", "city", "area", "partner_id", "onboarding_date",
                  "phone", "est_monthly_sales", "risk_grade", "kyc_status", "status", "created_at"],
    "credit_applications": ["application_id", "merchant_id", "application_date", "requested_limit",
                            "approved_limit", "decision", "rejection_reason", "decision_date",
                            "reviewed_by", "created_at"],
    "credit_limits": ["limit_id", "merchant_id", "application_id", "credit_limit", "effective_from",
                      "effective_to", "change_reason", "created_at"],
    "loans": ["loan_id", "merchant_id", "application_id", "product_type", "disbursement_date",
              "principal_amount", "fee_rate_pct", "fee_amount", "tenure_days", "installment_count",
              "maturity_date", "loan_status", "approved_by", "created_at"],
    "repayment_schedule": ["schedule_id", "loan_id", "installment_no", "due_date", "principal_due",
                           "fee_due", "total_due", "status", "created_at"],
    "repayments": ["repayment_id", "loan_id", "schedule_id", "payment_date", "amount_paid",
                   "payment_method", "days_late", "late_fee", "collected_by", "created_at"],
    "collection_activities": ["activity_id", "loan_id", "activity_date", "activity_type", "outcome",
                              "promised_date", "promised_amount", "agent_id", "created_at"],
    "write_offs": ["write_off_id", "loan_id", "write_off_date", "outstanding_amount", "recovered_later",
                   "reason", "approved_by", "created_at"],
    "operating_expenses": ["expense_id", "expense_month", "department_id", "category", "amount",
                           "description", "created_at"],
    "budget": ["budget_id", "budget_month", "department_id", "metric", "target_value", "created_at"],
}
INT_COLS = {"tenure_days", "installment_count", "installment_no", "days_late"}
LOAD_ORDER = list(COLUMNS)


def build_everything():
    print("Building partners, staff and merchants...")
    partners = build_partners()
    employees = build_employees()
    departments = pd.DataFrame([dict(department_id=did, department_name=name,
                                     head_employee_id=employees[i]["employee_id"],
                                     created_at=datetime(2021, 3, 1, 10, 0))
                                for i, (did, name) in enumerate(DEPARTMENTS)])
    merchants = build_merchants()

    print("Building credit applications and limits...")
    apps, limits = build_applications(merchants, employees)

    print("Building loans and repayments (takes a minute)...")
    loans, schedules, payments = build_loans(merchants, employees)
    link_loans_to_applications(loans, apps)
    schedules, payments, write_offs = finish_schedule_and_payments(loans, schedules, payments)

    # merchants with a written-off loan get blocked and their limit frozen
    wo_by_merchant = {}
    loan_merchant = {l["loan_id"]: l["merchant_id"] for l in loans}
    for w in write_offs:
        mid = loan_merchant[w["loan_id"]]
        wo_by_merchant[mid] = min(wo_by_merchant.get(mid, date.max), w["write_off_date"])
    for m in merchants:
        if m["merchant_id"] in wo_by_merchant:
            m["status"] = "blocked"
    for mid, day in wo_by_merchant.items():
        limits.append(dict(merchant_id=mid, application_id=None, credit_limit=0.0,
                           effective_from=day, effective_to=None, change_reason="frozen"))
    for m in merchants:                                              # partner paused
        if m["partner_id"] == BAD_PARTNER and m["approve_day"] and m["merchant_id"] not in wo_by_merchant:
            limits.append(dict(merchant_id=m["merchant_id"], application_id=None, credit_limit=0.0,
                               effective_from=BAD_PARTNER_PAUSED_ON, effective_to=None,
                               change_reason="frozen"))
    limits.sort(key=lambda r: (r["merchant_id"], r["effective_from"]))
    for a, b in zip(limits, limits[1:]):                             # close the previous limit
        if a["merchant_id"] == b["merchant_id"]:
            a["effective_to"] = b["effective_from"] - timedelta(days=1)
    for i, r in enumerate(sorted(limits, key=lambda r: r["effective_from"]), start=1):
        r["limit_id"] = f"CL{i:05d}"
        r["created_at"] = stamp(r["effective_from"])

    write_offs.sort(key=lambda w: w["write_off_date"])
    approvers = [e["employee_id"] for e in employees if e["job_title"] in ("Head of Credit", "Head of Finance")]
    for i, w in enumerate(write_offs, start=1):
        w["write_off_id"] = f"W{i:05d}"
        w["approved_by"] = pick(approvers)
        w["created_at"] = stamp(w["write_off_date"])

    schedules.sort(key=lambda s: (s["due_date"], s["loan_id"], s["installment_no"]))
    sched_id = {}
    loan_created = {l["loan_id"]: l["created_at"] for l in loans}
    for i, s in enumerate(schedules, start=1):
        s["schedule_id"] = f"S{i:08d}"
        s["created_at"] = loan_created[s["loan_id"]]
        sched_id[(s["loan_id"], s["installment_no"])] = s["schedule_id"]
    for p in payments:
        p["schedule_id"] = sched_id[(p["loan_id"], p["_k"])]

    print("Building collection activities...")
    acts = build_collection_activities(loans, schedules, employees)

    print("Building expenses and budget...")
    expenses = build_expenses(employees, loans, payments, acts, apps, merchants, partners)
    budget = build_budget(loans, schedules, merchants, expenses)

    print("Adding data quality issues...")
    quality_log = add_quality_issues(merchants, loans, payments)

    payments.sort(key=lambda p: (p["payment_date"], p["loan_id"]))
    for i, p in enumerate(payments, start=1):
        p["repayment_id"] = f"R{i:07d}"
        p["created_at"] = stamp(p["payment_date"], 8, 22)

    tables = {
        "partners": partners,
        "departments": departments,
        "employees": pd.DataFrame(employees),
        "merchants": pd.DataFrame(merchants),
        "credit_applications": pd.DataFrame(apps),
        "credit_limits": pd.DataFrame(limits),
        "loans": pd.DataFrame(loans),
        "repayment_schedule": pd.DataFrame(schedules),
        "repayments": pd.DataFrame(payments),
        "collection_activities": pd.DataFrame(acts),
        "write_offs": pd.DataFrame(write_offs),
        "operating_expenses": pd.DataFrame(expenses),
        "budget": pd.DataFrame(budget),
    }
    for name, df in tables.items():
        df = df[COLUMNS[name]].copy()
        for c in df.columns:
            if c in INT_COLS:
                df[c] = df[c].astype("Int64")
        tables[name] = df
    return tables, quality_log


def save_csvs(tables):
    raw = os.path.join(OUT_DIR, "raw")
    os.makedirs(raw, exist_ok=True)
    for name, df in tables.items():
        df.to_csv(os.path.join(raw, f"{name}.csv"), index=False)
    print(f"CSV files saved in {os.path.abspath(raw)}")


def save_budget_excel(budget, departments):
    """The budget as finance would send it: one row per target, months across."""
    folder = os.path.join(OUT_DIR, "budget")
    os.makedirs(folder, exist_ok=True)
    b = budget.merge(departments[["department_id", "department_name"]], on="department_id")
    b["month"] = pd.to_datetime(b["budget_month"]).dt.strftime("%b-%Y")
    order = pd.to_datetime(b["budget_month"]).dt.strftime("%b-%Y").unique()
    wide = b.pivot_table(index=["department_name", "metric"], columns="month",
                         values="target_value", aggfunc="sum")[list(order)].reset_index()
    wide = wide.rename(columns={"department_name": "Department", "metric": "Metric"})
    path = os.path.join(folder, "Budget_2023_2024.xlsx")
    with pd.ExcelWriter(path, engine="openpyxl") as xl:
        wide.to_excel(xl, sheet_name="Budget", index=False)
        pd.DataFrame({"Notes": [
            "Monthly targets. 2023 plan set in Dec 2022, 2024 plan set in Dec 2023.",
            "Amounts in PKR, new merchants as a count.",
        ]}).to_excel(xl, sheet_name="Notes", index=False)
    print(f"Budget Excel saved: {os.path.abspath(path)}")


def load_to_postgres(tables, args):
    import psycopg2

    password = getpass.getpass(f"PostgreSQL password for user '{args.user}': ")
    conn = psycopg2.connect(host=args.host, port=args.port, dbname=args.db,
                            user=args.user, password=password)
    try:
        with conn:
            with conn.cursor() as cur:
                # start clean so the script can be run again
                cur.execute("TRUNCATE " + ", ".join(reversed(LOAD_ORDER)) + " CASCADE;")
                for name in LOAD_ORDER:
                    df = tables[name]
                    if name == "departments":
                        df = df.assign(head_employee_id=None)   # heads are set after employees exist
                    buf = io.StringIO()
                    df.to_csv(buf, index=False)
                    buf.seek(0)
                    cols = ", ".join(df.columns)
                    cur.copy_expert(f"COPY {name} ({cols}) FROM STDIN WITH (FORMAT csv, HEADER true, NULL '')", buf)
                    print(f"  loaded {name:<22} {len(df):>7,} rows")
                    if name == "employees":
                        for _, r in tables["departments"].iterrows():
                            cur.execute("UPDATE departments SET head_employee_id = %s WHERE department_id = %s",
                                        (r["head_employee_id"], r["department_id"]))
        print("All tables loaded into PostgreSQL.")
    finally:
        conn.close()


def main():
    parser = argparse.ArgumentParser(description="Prepare source tables for the Muawin BI Project")
    parser.add_argument("--csv-only", action="store_true", help="save CSV files, skip the database")
    parser.add_argument("--host", default="localhost")
    parser.add_argument("--port", default=5432, type=int)
    parser.add_argument("--db", default="muawin_bi")
    parser.add_argument("--user", default="postgres")
    args = parser.parse_args()

    tables, quality_log = build_everything()

    print("\nRows per table:")
    for name, df in tables.items():
        print(f"  {name:<22} {len(df):>7,}")
    print("\nData quality issues in source tables:")
    for line in quality_log:
        print("  - " + line)
    print()

    save_csvs(tables)
    save_budget_excel(tables["budget"], tables["departments"])

    if not args.csv_only:
        print("\nLoading into PostgreSQL...")
        load_to_postgres(tables, args)


if __name__ == "__main__":
    main()
