# Data Profile — Retail ETL Demo

**Profiled:** 2026-12-18
**Profiled with:** DuckDB 1.x, queries in `profile.sql`
**Source file:** `data/raw/train.csv` (2,129,689 bytes, 9,800 data rows + header)

> This is a point-in-time snapshot of what was known before any modeling. It is
> not revised as the project progresses; later discoveries are appended with a
> date rather than edited in.

---

## 1. What this dataset actually is

Despite the filename `train.csv`, this is **not** the Walmart Store Sales
Forecasting dataset. It is the **Sample Superstore** dataset: US office-supply
retail order lines, widely distributed as a Tableau/Kaggle sample.

The companion files `stores.csv`, `features.csv` and `test.csv` referenced in
`LAYER1_GUIDE.md` do not exist for this source and are not applicable — a
Superstore extract is a single denormalized table.

**Implication for the project:** this is transactional order-line data, not
weekly aggregate store data. It supports customer, product, geography and
shipping analysis. It does **not** support store-level or per-square-foot
analysis (no store attributes), nor markdown/promo lift analysis (no
promotional columns). See §6.

---

## 2. Grain

**One row = one product line on one customer order.**

Verified:

| Check | Result |
|---|---|
| `count(*)` | 9,800 |
| `count(DISTINCT "Row ID")` | 9,800 — `Row ID` is a unique surrogate key |
| `GROUP BY "Order ID","Product ID" HAVING count(*) > 1` | **8 groups, 16 rows** — see Finding F-1 |

So `Row ID` is unique, but the *business* key (order + product) is not quite.
The natural grain is order-line; 8 order/product pairs appear twice.

Derived grains present in the same table:

| Entity | Distinct count |
|---|---|
| Orders (`Order ID`) | 4,922 |
| Customers (`Customer ID`) | 793 |
| Products (`Product ID`) | 1,861 |
| Product names | 1,849 |
| States | 49 |
| Cities | 529 |
| Countries | 1 (United States only) |

Average 1.99 lines per order.

---

## 3. Shape and coverage

| | |
|---|---|
| Rows | 9,800 |
| Columns | 18 |
| Order date range | 2015-01-03 → 2018-12-30 (4 calendar years) |
| Ship date range | 2015-01-07 → 2019-01-05 |
| Distinct order dates | 1,230 of 1,458 calendar days (84%) |
| Total sales | $2,261,536.78 |

Volume grows year over year, which is worth knowing before reading any trend as
a business finding:

| Year | Rows | Orders | Sales |
|---|---|---|---|
| 2015 | 1,953 | 947 | $479,856 |
| 2016 | 2,055 | 1,019 | $459,436 |
| 2017 | 2,534 | 1,295 | $600,193 |
| 2018 | 3,258 | 1,661 | $722,052 |

The 228 days with no orders are almost certainly non-trading days (weekends and
holidays), not missing data — but this has **not** been verified and should be
before any "sales by day of week" analysis. *Open question.*

---

## 4. Columns

| # | Column | Type (as loaded) | Null % | Distinct | Range / top values |
|---|---|---|---|---|---|
| 1 | Row ID | INT | 0% | 9,800 | 1 – 9,800; surrogate key |
| 2 | Order ID | STRING | 0% | 4,922 | pattern `CA-YYYY-NNNNNN` |
| 3 | Order Date | STRING → DATE | 0% | 1,230 | 2015-01-03 – 2018-12-30 |
| 4 | Ship Date | STRING → DATE | 0% | — | 2015-01-07 – 2019-01-05 |
| 5 | Ship Mode | STRING | 0% | 4 | Standard 5,859 / Second 1,902 / First 1,501 / Same Day 538 |
| 6 | Customer ID | STRING | 0% | 793 | pattern `XX-NNNNN` |
| 7 | Customer Name | STRING | 0% | 793 | 1:1 with Customer ID (verified) |
| 8 | Segment | STRING | 0% | 3 | Consumer 5,101 / Corporate 2,953 / Home Office 1,746 |
| 9 | Country | STRING | 0% | 1 | United States — zero information, drop |
| 10 | City | STRING | 0% | 529 | 55 city names span >1 state (F-4) |
| 11 | State | STRING | 0% | 49 | 48 states + DC; see F-5 |
| 12 | Postal Code | STRING | **0.11%** | — | length 4–5 (F-3); 11 nulls (F-2) |
| 13 | Region | STRING | 0% | 4 | West 3,140 / East 2,785 / Central 2,277 / South 1,598 |
| 14 | Product ID | STRING | 0% | 1,861 | pattern `CAT-SUB-NNNNNNNN` |
| 15 | Category | STRING | 0% | 3 | Office Supplies 5,909 / Furniture 2,078 / Technology 1,813 |
| 16 | Sub-Category | STRING | 0% | 17 | clean 1:N under Category (verified) |
| 17 | Product Name | STRING | 0% | 1,849 | inconsistent with Product ID (F-6) |
| 18 | Sales | DOUBLE | 0% | — | $0.44 – $22,638.48; see §5 |

Note the dataset carries **only `Sales`** — no Quantity, Discount or Profit.
Standard Superstore has all four, so this extract is trimmed. Per-unit,
margin and discount analysis are all impossible here.

### Sales distribution

| Statistic | Value |
|---|---|
| Min | $0.44 |
| Median | $54.49 |
| Mean | $230.77 |
| Max | $22,638.48 |
| Sum | $2,261,536.78 |
| Non-positive values | **0** |

Mean is 4.2x the median — strongly right-skewed. 4.7% of rows (sales > $1,000)
account for **43.2%** of total revenue.

### Category structure

| Category | Sub-categories | Rows | Sales |
|---|---|---|---|
| Technology | 4 | 1,813 | $827,456 |
| Furniture | 4 | 2,078 | $728,659 |
| Office Supplies | 9 | 5,909 | $705,422 |

Office Supplies is 60% of lines but the smallest revenue — high-frequency,
low-value. Technology is the inverse.

### Fulfilment

| | |
|---|---|
| Mean ship lag | 3.96 days |
| Max ship lag | 7 days |
| Ship date before order date | **0 rows** |

No impossible dates. Ship lag is tightly bounded, consistent with the four
named ship modes.

---

## 5. Findings

### F-1 — Duplicate order/product pairs
**8 pairs, 16 rows (0.16%).** Same `Order ID` + `Product ID` appearing twice
with distinct `Row ID`s.
*Decision:* **Open.** Could be genuine (same item added twice to one order, a
split shipment) or a true duplicate. With no Quantity column there is no way to
tell from the data. Keep all rows so the mart reconciles to source at
$2,261,536.78; do not treat `(Order ID, Product ID)` as a primary key. Revisit
if a line-level dedupe is ever needed.

### F-2 — Missing postal codes, all in one city
**11 rows (0.11%), every one Burlington, Vermont.** Not randomly distributed —
a single-city gap.
*Decision:* leave NULL. Geography analysis rolls up to City/State/Region, none
of which are affected. Do not impute. Flag in `dim_geography` if one is built.

### F-3 — Postal codes stripped of leading zeros
**429 rows (4.4%) have a 4-character postal code.** US ZIP codes are 5 digits;
these are Northeast ZIPs beginning with `0` (e.g. `01013` stored as `1013`),
lost to numeric type inference somewhere upstream.
*Decision:* load `Postal Code` as **STRING, not INT**, and left-pad to 5 with
`LPAD(postal_code, 5, '0')` in staging. This matters for any map visual in
Tableau or Power BI, which will fail to geocode a 4-digit ZIP.

### F-4 — City names spanning multiple states
**55 city names appear in more than one state.** Expected and correct —
Columbus OH and Columbus GA are different places.
*Decision:* no fix. Recorded because it means **City alone is not a valid key**.
Any city-level grouping must be `(City, State)`, or two real places will be
silently merged. This is the most likely source of a wrong number in this
dataset.

### F-5 — 49 states, not 50
48 states plus the District of Columbia. Two states have no orders at all.
*Decision:* expected for a sample; nothing to fix. Note it so a map with blank
states isn't read as a data-loading failure.

### F-6 — Product ID and Product Name disagree
- **32 Product IDs map to more than one Product Name**
- **16 Product Names map to more than one Product ID**

This is the only genuinely dirty dimension here, and it is bidirectional: the
same ID has been reused for differently-named items, and the same item name
exists under multiple IDs (1,861 IDs vs 1,849 names).
*Decision:* build `dim_product` keyed on **`Product ID`**, taking the most
recent (or most frequent) name per ID, and document the collision count in the
data dictionary. Never join or group on `Product Name` — it is a label, not a
key. A product-level count will be approximate either way; say so wherever it
is reported.

### F-7 — Heavy right skew in Sales
4.7% of rows drive 43.2% of revenue; the top line is $22,638 against a $54
median. The top 5 are all Copiers or Machines.
*Decision:* legitimate data, keep all of it. But report **median alongside
mean** in any per-order or per-line summary, and avoid mean-based tiles on a
dashboard without context — a single copier sale visibly moves a monthly
average. Consider a log scale for distribution charts.

### F-8 — Dates are DD/MM/YYYY
Verified: the maximum first component is 31 and the maximum second is 12, so
the format is unambiguously day-first.
*Decision:* parse explicitly with `strptime(col, '%d/%m/%Y')`. **Do not rely on
autodetect.** Most tooling defaults to US month-first, which would silently
parse `08/11/2017` as 8 August instead of 11 November and corrupt every date in
the set. This is the highest-risk item in this profile: it fails silently and
produces plausible-looking wrong answers.

### F-9 — Sales carries 4 decimal places, not 2
**3,931 rows (40.1%) have 3 or 4 decimal places** (e.g. `957.5775`), a
by-product of discounts applied upstream. Found while building staging: casting
to `DECIMAL(12,2)` rounds each row and drifts the total by **$0.19**, which
fails the source reconciliation check.
*Decision:* store as `DECIMAL(14,4)`, preserving full source precision, and
round only at presentation time. Recorded because a 19-cent discrepancy on $2.26M
is exactly the kind of error that looks like a rounding artifact, gets waved
through, and then turns out to be a real logic bug somewhere else.

---

## 6. Consequences for the project plan

`LAYER1_GUIDE.md` was written against the Walmart dataset. With Superstore
instead:

**Still works, unchanged:**
- Star schema approach, staging → mart layering
- `dim_date`, and a date spine
- Window functions, CTEs, conditional aggregation, anti-joins
- Data-quality audit table and source reconciliation
- The BigQuery partition/cluster and bytes-scanned optimization

**Needs replacing:**
| Guide step | Problem | Replacement |
|---|---|---|
| `dim_store`, sales per sq ft | no store or size columns | `dim_customer` + `dim_geography`; revenue per customer |
| Markdown lift (6f) | no promo columns | ship-mode / segment margin-free comparison, or RFM |
| Weekly comps (6d) | grain is daily order lines | aggregate to month first; 52-week `LAG` becomes 12-month |
| ABC on departments | no departments | ABC on **Sub-Category** or Product ID — works well, 17 sub-categories |

**New analyses this data supports that Walmart's didn't:** customer cohort
retention by first-order month, RFM segmentation, repeat-purchase rate, basket
composition by category, and ship-mode mix by segment. Cohort analysis in
particular is a strong portfolio piece and needs exactly this grain.

**Scale caveat:** 9,800 rows and 2 MB. This is small — too small for the
BigQuery partitioning story in step 8 to show a meaningful bytes-scanned
difference, since the whole table fits well under one partition's worth of
data. Either generate synthetic volume, use the full 9,994-row Superstore with
all columns plus a larger source, or reframe step 8 around query *design*
(column pruning, pre-aggregation) and state plainly that the dataset is too
small for partition pruning to pay. Overstating a speedup on 2 MB of data is
worse than not claiming one.

---

## 7. Open questions

1. Are the 228 order-free days genuinely non-trading days? Verify against day
   of week before any weekday analysis.
2. Are the 8 duplicate order/product pairs real or artifacts? Unanswerable from
   this extract alone.
3. Is a fuller Superstore extract available with Quantity, Discount and Profit?
   It would roughly double the analyses possible and is the same dataset.
