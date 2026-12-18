# Layer 1: The SQL Warehouse on BigQuery — Beginner Walkthrough

Goal: retail data loaded into BigQuery, modeled as a star schema, with analysis
queries, data-quality checks, and a documented cost/performance optimization —
then exposed to Power BI and Tableau in Layer 2 and 3.

Time: roughly 10-14 hours over a few sittings.
Cost: $0. The BigQuery sandbox is free and needs no credit card.

---

## Why BigQuery, and the two-tool setup

BigQuery is a cloud data warehouse. You write SQL in a browser tab, Google runs
it across however many machines it needs, and you pay for bytes scanned rather
than for a server. It is the warehouse behind a large share of analytics jobs,
and "I have built and queried a cloud warehouse" is a materially stronger line
on a resume than "I have a database on my laptop."

You will use **two** tools, and this is deliberate — it mirrors how real teams
work:

| | DuckDB (local) | BigQuery (cloud) |
|---|---|---|
| Role | profiling, prototyping, iterating | the warehouse of record |
| Why | instant, free, offline, no quotas | the portfolio artifact, what BI connects to |

The reason to prototype locally first: in BigQuery every careless `SELECT *` on
a big table burns free-tier quota, and the edit-run loop is slower because each
query is a network round-trip. Work out your logic on a local copy, then
promote the finished model to the cloud. Saying exactly that in an interview
reads as cost-awareness, which is a real and valued instinct on a BigQuery team.

If you would rather use only one tool, use BigQuery alone and skip the DuckDB
steps. You'll be fine. The hybrid is better practice.

---

## Step 0 — Set up both tools (45 min)

### DuckDB (local)

    winget install DuckDB.cli
    duckdb --version

Inside a `duckdb retail.duckdb` shell: `.tables` lists tables, `.read f.sql`
runs a file, `.quit` exits.

### BigQuery sandbox (cloud)

1. Go to **console.cloud.google.com/bigquery** and sign in with any Google
   account.
2. Accept the prompt to create a project. Name it `retail-analytics`. Note the
   **project ID** it generates (something like `retail-analytics-451203`) —
   you'll need it everywhere.
3. You are now in the **sandbox**: free, no billing account, no card. Its
   limits: 1 TB of query processing per month (you will use a fraction of a
   percent), 10 GB of storage, and **tables expire after 60 days** unless you
   change it. Your dataset is ~500 MB, so none of this will bite you.
4. In the left panel, click your project → **Create dataset**:
   - Dataset ID: `staging`, Location: `US`
   - Repeat for `mart`

A **dataset** in BigQuery is roughly a schema, or a folder of tables. Fully
qualified names look like `` `project-id.dataset.table` `` — note the
backticks, which BigQuery requires when the name contains hyphens, and your
project ID almost certainly does.

### The CLI (optional but recommended)

    # install the Google Cloud CLI, then:
    gcloud auth login
    gcloud config set project YOUR-PROJECT-ID
    bq ls

The `bq` tool lets you run your .sql files from the terminal instead of pasting
into the browser, which is how you'll make the pipeline one command in step 9.

---

## Step 1 — Get the data (20 min)

Download the **Walmart Recruiting - Store Sales Forecasting** dataset from
Kaggle (free account). Four CSVs:

| File | What it is | Grain (one row = ) |
|---|---|---|
| `train.csv` | weekly sales | store x department x week |
| `stores.csv` | store list | one store |
| `features.csv` | weekly context (markdowns, CPI, fuel, holiday) | store x week |
| `test.csv` | future weeks, no sales | ignore it |

Put them in `data/raw/`.

"Grain" is the most important idea in this layer. Before writing any SQL, say
out loud what one row of each file means. Most wrong numbers in analytics come
from joining tables of different grain and double-counting.

---

## Step 2 — Profile the data locally (30 min)

Do this in DuckDB, not BigQuery — it is exactly the exploratory thrash that
wastes cloud quota. Run these one at a time and read the output.

```sql
SELECT * FROM 'data/raw/train.csv' LIMIT 10;

SELECT count(*) FROM 'data/raw/train.csv';

SELECT min(Date), max(Date) FROM 'data/raw/train.csv';

-- Is the grain what I think it is? 0 rows back = nothing is duplicated.
SELECT Store, Dept, Date, count(*)
FROM 'data/raw/train.csv'
GROUP BY Store, Dept, Date
HAVING count(*) > 1;

-- Negative sales? (returns — yes, and it matters later)
SELECT count(*) FROM 'data/raw/train.csv' WHERE Weekly_Sales < 0;
```

`GROUP BY ... HAVING count(*) > 1` is the duplicate-check pattern. You will use
it constantly.

Write your findings into `docs/data-profile.md`. A candidate who profiled the
data before trusting it stands out.

---

## Step 3 — Load the raw CSVs into BigQuery (45 min)

Two ways. Use the CLI if you installed it — it's repeatable and shows up well in
the repo.

**CLI (preferred):**

```powershell
bq load --autodetect --source_format=CSV --replace staging.raw_sales data/raw/train.csv
```

```powershell
bq load --autodetect --source_format=CSV --replace staging.raw_stores data/raw/stores.csv
```

```powershell
bq load --autodetect --source_format=CSV --replace staging.raw_features data/raw/features.csv
```

`--autodetect` infers column names and types from the header row. `--replace`
makes the command re-runnable.

**Console (if you skipped the CLI):** dataset `staging` → **Create table** →
Source: Upload → pick the CSV → Table name `raw_sales` → Schema: check
**Auto detect** → Create. Repeat per file.

Verify in the BigQuery query editor:

```sql
SELECT count(*) FROM `YOUR-PROJECT-ID.staging.raw_sales`;
```

Replace `YOUR-PROJECT-ID` throughout this guide with your own. The backticks are
required.

One autodetect quirk to check: confirm `Date` landed as `DATE` and not `STRING`.
Click the table → Schema tab. If it came in as a string, the staging layer in
the next step casts it anyway, so don't fight the loader.

---

## Step 4 — Staging layer in BigQuery (45 min)

Staging = raw data with types fixed and columns renamed to snake_case. No
business logic, no joins, one staging table per source file.

`sql/bigquery/01_staging.sql`:

```sql
CREATE OR REPLACE TABLE `YOUR-PROJECT-ID.staging.stg_sales` AS
SELECT
    Store                AS store_id,
    Dept                 AS dept_id,
    CAST(Date AS DATE)   AS week_date,
    Weekly_Sales         AS weekly_sales,
    IsHoliday            AS is_holiday
FROM `YOUR-PROJECT-ID.staging.raw_sales`;

CREATE OR REPLACE TABLE `YOUR-PROJECT-ID.staging.stg_stores` AS
SELECT
    Store  AS store_id,
    Type   AS store_type,
    Size   AS store_size_sqft
FROM `YOUR-PROJECT-ID.staging.raw_stores`;

CREATE OR REPLACE TABLE `YOUR-PROJECT-ID.staging.stg_features` AS
SELECT
    Store               AS store_id,
    CAST(Date AS DATE)  AS week_date,
    Temperature         AS temperature_f,
    Fuel_Price          AS fuel_price,
    MarkDown1           AS markdown_1,
    MarkDown2           AS markdown_2,
    MarkDown3           AS markdown_3,
    MarkDown4           AS markdown_4,
    MarkDown5           AS markdown_5,
    CPI                 AS cpi,
    Unemployment        AS unemployment_rate,
    IsHoliday           AS is_holiday
FROM `YOUR-PROJECT-ID.staging.raw_features`;
```

Concepts: `CREATE TABLE AS SELECT` (CTAS) materializes a query as a table.
`CREATE OR REPLACE` makes the script re-runnable — always write re-runnable
scripts, so a failed run is fixed by rerunning rather than by hand-cleanup.

---

## Step 5 — Build the star schema (2 hours)

A star schema has **fact** tables (measurable events, many rows, mostly IDs and
numbers) surrounded by **dimension** tables (descriptive context, few rows,
mostly text). It is fast to aggregate and it is the shape Power BI and Tableau
are built to consume. This is the most valuable thing in Layer 1.

```
          dim_date
              |
dim_store --- fct_weekly_sales --- dim_dept
```

### `sql/bigquery/02_dimensions.sql`

```sql
-- A date dimension: one row per calendar date, with every attribute you might
-- slice by. Build it once and every time-based question gets easier.
CREATE OR REPLACE TABLE `YOUR-PROJECT-ID.mart.dim_date` AS
SELECT
    date_key,
    EXTRACT(YEAR      FROM date_key)       AS year,
    EXTRACT(QUARTER   FROM date_key)       AS quarter,
    EXTRACT(MONTH     FROM date_key)       AS month,
    FORMAT_DATE('%B', date_key)            AS month_name,
    EXTRACT(WEEK      FROM date_key)       AS week_of_year,
    EXTRACT(DAYOFWEEK FROM date_key)       AS day_of_week,   -- 1 = Sunday
    FORMAT_DATE('%A', date_key)            AS day_name,
    EXTRACT(DAYOFWEEK FROM date_key) IN (1, 7) AS is_weekend,
    -- fiscal year starting in February, as many retailers use
    CASE WHEN EXTRACT(MONTH FROM date_key) = 1
         THEN EXTRACT(YEAR FROM date_key) - 1
         ELSE EXTRACT(YEAR FROM date_key) END AS fiscal_year
FROM UNNEST(GENERATE_DATE_ARRAY(DATE '2010-01-01', DATE '2013-12-31')) AS date_key;

CREATE OR REPLACE TABLE `YOUR-PROJECT-ID.mart.dim_store` AS
SELECT
    store_id,
    store_type,
    store_size_sqft,
    CASE
        WHEN store_size_sqft >= 150000 THEN 'Supercenter'
        WHEN store_size_sqft >=  80000 THEN 'Large'
        WHEN store_size_sqft >=  40000 THEN 'Medium'
        ELSE 'Small'
    END AS size_band
FROM `YOUR-PROJECT-ID.staging.stg_stores`;

-- The dataset gives department numbers only. A small dimension with readable
-- names is fine; say in the README that the names are synthetic.
CREATE OR REPLACE TABLE `YOUR-PROJECT-ID.mart.dim_dept` AS
SELECT DISTINCT
    dept_id,
    CONCAT('Dept ', CAST(dept_id AS STRING)) AS dept_name
FROM `YOUR-PROJECT-ID.staging.stg_sales`;
```

New BigQuery pieces: `GENERATE_DATE_ARRAY` builds a date range as an array and
`UNNEST` turns that array into rows — the standard date-spine idiom. `EXTRACT`
pulls date parts, `FORMAT_DATE` formats them, `CONCAT` joins strings. Note that
`EXTRACT(DAYOFWEEK)` is **1-based with Sunday = 1**, which trips people up.

### `sql/bigquery/03_facts.sql`

This is where you partition and cluster — the BigQuery-specific design decision
that step 8 will measure.

```sql
CREATE OR REPLACE TABLE `YOUR-PROJECT-ID.mart.fct_weekly_sales`
PARTITION BY DATE_TRUNC(week_date, MONTH)
CLUSTER BY store_id, dept_id
AS
SELECT
    s.store_id,
    s.dept_id,
    s.week_date,
    s.weekly_sales,
    s.is_holiday,
    -- markdown columns are NULL before late 2011; coalesce so sums work
    COALESCE(f.markdown_1, 0) + COALESCE(f.markdown_2, 0)
      + COALESCE(f.markdown_3, 0) + COALESCE(f.markdown_4, 0)
      + COALESCE(f.markdown_5, 0) AS total_markdown,
    f.cpi,
    f.unemployment_rate,
    f.fuel_price,
    f.temperature_f
FROM `YOUR-PROJECT-ID.staging.stg_sales` s
LEFT JOIN `YOUR-PROJECT-ID.staging.stg_features` f
    ON s.store_id = f.store_id
   AND s.week_date = f.week_date;
```

**Partitioning** splits the table by date into separate physical chunks, so a
query filtered to one date range reads only those chunks instead of the whole
table. **Clustering** sorts rows within each partition by the named columns, so
a filter on `store_id` can skip blocks. Together they are *the* BigQuery cost
lever — they're why your bill and your query time drop, and understanding them
is the difference between a BigQuery user and a BigQuery analyst. Monthly
partitions suit weekly data; daily would create too many thin partitions.

**Why `LEFT JOIN` and not `JOIN`:** an inner join silently drops sales rows with
no matching features row. `LEFT JOIN` keeps every sales row and leaves the
context columns NULL. From a fact to its context you almost always want LEFT
JOIN, so you never lose money rows.

**Why the join is on two columns:** `stg_features` grain is store x week. Join
on store alone and every sales row multiplies by ~143 weeks. Check you didn't:

```sql
SELECT count(*) FROM `YOUR-PROJECT-ID.staging.stg_sales`;        -- note this
SELECT count(*) FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales`;    -- must match
```

Row count before and after every join. Build that habit now.

---

## Step 6 — The analysis queries (3-4 hours, the main event)

One file each under `sql/bigquery/analysis/`. Build in this order — each adds
one concept. These are what a hiring manager actually reads.

### 6a. Aggregation and joins — sales by store type and year

```sql
SELECT
    d.year,
    st.store_type,
    ROUND(SUM(f.weekly_sales), 0)                              AS total_sales,
    ROUND(SUM(f.weekly_sales) / COUNT(DISTINCT f.store_id), 0) AS sales_per_store,
    COUNT(DISTINCT f.store_id)                                 AS store_count
FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales` f
JOIN `YOUR-PROJECT-ID.mart.dim_store` st ON f.store_id = st.store_id
JOIN `YOUR-PROJECT-ID.mart.dim_date`  d  ON f.week_date = d.date_key
GROUP BY d.year, st.store_type
ORDER BY d.year, total_sales DESC;
```

Concepts: joining a fact to two dimensions, multi-key `GROUP BY`,
`COUNT(DISTINCT ...)`, a derived ratio metric.

### 6b. Sales per square foot — a real retail KPI

```sql
WITH store_year AS (
    SELECT
        f.store_id,
        d.year,
        SUM(f.weekly_sales) AS annual_sales
    FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales` f
    JOIN `YOUR-PROJECT-ID.mart.dim_date` d ON f.week_date = d.date_key
    GROUP BY f.store_id, d.year
)
SELECT
    sy.year,
    sy.store_id,
    st.store_type,
    st.store_size_sqft,
    ROUND(sy.annual_sales, 0)                      AS annual_sales,
    ROUND(sy.annual_sales / st.store_size_sqft, 2) AS sales_per_sqft
FROM store_year sy
JOIN `YOUR-PROJECT-ID.mart.dim_store` st ON sy.store_id = st.store_id
WHERE sy.year = 2011
ORDER BY sales_per_sqft DESC;
```

Concepts: the **CTE** (`WITH name AS (...)`) — a named intermediate result you
reference later in the same query. Use CTEs instead of nested subqueries; they
read top-to-bottom like steps in a recipe. This single habit makes your SQL look
senior.

### 6c. Window functions — rolling 4-week average

The concept that separates beginner from intermediate SQL. Learn it properly.

```sql
WITH weekly AS (
    SELECT store_id, week_date, SUM(weekly_sales) AS sales
    FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales`
    GROUP BY store_id, week_date
)
SELECT
    store_id,
    week_date,
    ROUND(sales, 0) AS sales,
    ROUND(AVG(sales) OVER (
        PARTITION BY store_id
        ORDER BY week_date
        ROWS BETWEEN 3 PRECEDING AND CURRENT ROW
    ), 0) AS rolling_4wk_avg
FROM weekly
ORDER BY store_id, week_date;
```

Reading `OVER (...)`:
- `PARTITION BY store_id` — restart the calculation per store (like GROUP BY,
  but without collapsing rows)
- `ORDER BY week_date` — defines what "previous" means
- `ROWS BETWEEN 3 PRECEDING AND CURRENT ROW` — the window is this row plus the
  three before it

The key difference from `GROUP BY`: a window function keeps every row and adds a
column; `GROUP BY` collapses rows. When you want detail *and* a summary beside
it, you want a window function.

### 6d. LAG — week-over-week and year-over-year comps

```sql
WITH weekly AS (
    SELECT store_id, week_date, SUM(weekly_sales) AS sales
    FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales`
    GROUP BY store_id, week_date
),
with_prior AS (
    SELECT
        store_id,
        week_date,
        sales,
        LAG(sales, 1)  OVER (PARTITION BY store_id ORDER BY week_date) AS prior_week_sales,
        LAG(sales, 52) OVER (PARTITION BY store_id ORDER BY week_date) AS prior_year_sales
    FROM weekly
)
SELECT
    store_id,
    week_date,
    ROUND(sales, 0) AS sales,
    ROUND(100 * SAFE_DIVIDE(sales - prior_week_sales, prior_week_sales), 1) AS wow_pct,
    ROUND(100 * SAFE_DIVIDE(sales - prior_year_sales, prior_year_sales), 1) AS yoy_pct
FROM with_prior
WHERE prior_year_sales IS NOT NULL
ORDER BY store_id, week_date;
```

Concepts: `LAG(col, n)` reads a value n rows back within the partition.
**`SAFE_DIVIDE(a, b)`** returns NULL instead of erroring when b is zero — the
BigQuery-native alternative to wrapping the denominator in `NULLIF(x, 0)`. Both
work in BigQuery; `SAFE_DIVIDE` is idiomatic here and worth knowing, as the
`SAFE` pattern (e.g. `SAFE_CAST`) recurs throughout BigQuery.

### 6e. ABC classification — focus effort where the revenue is

Retail classifies products so the business controls A items (top ~70% of
revenue) tightly and C items loosely.

```sql
WITH dept_revenue AS (
    SELECT dept_id, SUM(weekly_sales) AS revenue
    FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales`
    WHERE weekly_sales > 0          -- exclude net-return weeks
    GROUP BY dept_id
),
ranked AS (
    SELECT
        dept_id,
        revenue,
        SAFE_DIVIDE(
            SUM(revenue) OVER (ORDER BY revenue DESC
                               ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW),
            SUM(revenue) OVER ()
        ) AS cumulative_share
    FROM dept_revenue
)
SELECT
    dept_id,
    ROUND(revenue, 0) AS revenue,
    ROUND(100 * cumulative_share, 1) AS cumulative_pct,
    CASE
        WHEN cumulative_share <= 0.70 THEN 'A'
        WHEN cumulative_share <= 0.90 THEN 'B'
        ELSE 'C'
    END AS abc_class
FROM ranked
ORDER BY revenue DESC;
```

Concepts: a running total via `SUM(...) OVER (ORDER BY ... ROWS BETWEEN
UNBOUNDED PRECEDING AND CURRENT ROW)`, a grand total via `SUM(...) OVER ()` with
an empty window, and `CASE WHEN` to bucket a continuous value.

### 6f. Markdown effectiveness — the analytical payoff

```sql
WITH dept_weekly AS (
    SELECT
        dept_id,
        week_date,
        SUM(weekly_sales)   AS sales,
        SUM(total_markdown) AS markdown
    FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales`
    WHERE week_date >= DATE '2011-11-01'   -- markdown data starts here
    GROUP BY dept_id, week_date
),
flagged AS (
    SELECT *, IF(markdown > 0, 'promo', 'no_promo') AS promo_flag
    FROM dept_weekly
)
SELECT
    dept_id,
    ROUND(AVG(IF(promo_flag = 'promo',    sales, NULL)), 0) AS avg_sales_promo,
    ROUND(AVG(IF(promo_flag = 'no_promo', sales, NULL)), 0) AS avg_sales_no_promo,
    ROUND(100 * SAFE_DIVIDE(
        AVG(IF(promo_flag = 'promo',    sales, NULL))
      - AVG(IF(promo_flag = 'no_promo', sales, NULL)),
        AVG(IF(promo_flag = 'no_promo', sales, NULL))
    ), 1) AS lift_pct,
    ROUND(SUM(markdown), 0) AS total_markdown_spend
FROM flagged
GROUP BY dept_id
HAVING COUNTIF(promo_flag = 'promo') >= 10
ORDER BY lift_pct DESC;
```

Concepts: **conditional aggregation** — averaging only the rows matching a
condition puts two cohorts side by side in one row. This is the pivot-in-SQL
pattern and it comes up in interviews constantly. BigQuery gives you two
shorthands worth knowing: `IF(cond, a, b)` for a two-branch `CASE`, and
`COUNTIF(cond)` for `COUNT(CASE WHEN cond THEN 1 END)`. `HAVING` filters *after*
grouping — here, dropping departments with too few promo weeks to mean anything.

Note honestly in your README that this is correlational: promotions are
scheduled into high-demand weeks, so `lift_pct` overstates the causal effect of
the markdown itself. Volunteering that limitation signals real analytical
judgment and costs you nothing.

---

## Step 7 — Data-quality checks (1 hour)

`sql/bigquery/05_quality_checks.sql`. The pattern: every check is a query
returning a test name and a pass/fail, all unioned into one audit table.

```sql
CREATE OR REPLACE TABLE `YOUR-PROJECT-ID.mart.dq_results` AS

-- 1. Fact table is not empty
SELECT
    'fct_weekly_sales_not_empty'     AS check_name,
    COUNT(*)                         AS actual_value,
    IF(COUNT(*) > 0, 'PASS', 'FAIL') AS status,
    CURRENT_TIMESTAMP()              AS checked_at
FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales`

UNION ALL

-- 2. No duplicates at the declared grain
SELECT 'fct_grain_is_unique', COUNT(*), IF(COUNT(*) = 0, 'PASS', 'FAIL'), CURRENT_TIMESTAMP()
FROM (
    SELECT store_id, dept_id, week_date
    FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales`
    GROUP BY store_id, dept_id, week_date
    HAVING COUNT(*) > 1
)

UNION ALL

-- 3. Referential integrity: every fact store_id exists in the dimension
SELECT 'fk_store_id_valid', COUNT(*), IF(COUNT(*) = 0, 'PASS', 'FAIL'), CURRENT_TIMESTAMP()
FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales` f
LEFT JOIN `YOUR-PROJECT-ID.mart.dim_store` st ON f.store_id = st.store_id
WHERE st.store_id IS NULL

UNION ALL

-- 4. Referential integrity: every week_date exists in dim_date
SELECT 'fk_week_date_valid', COUNT(*), IF(COUNT(*) = 0, 'PASS', 'FAIL'), CURRENT_TIMESTAMP()
FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales` f
LEFT JOIN `YOUR-PROJECT-ID.mart.dim_date` d ON f.week_date = d.date_key
WHERE d.date_key IS NULL

UNION ALL

-- 5. A column that must never be NULL
SELECT 'weekly_sales_not_null', COUNT(*), IF(COUNT(*) = 0, 'PASS', 'FAIL'), CURRENT_TIMESTAMP()
FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales`
WHERE weekly_sales IS NULL

UNION ALL

-- 6. Reconciliation: the mart total matches the raw source total
SELECT 'sales_total_reconciles', 0,
       IF(ABS(
            (SELECT SUM(weekly_sales) FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales`)
          - (SELECT SUM(Weekly_Sales)  FROM `YOUR-PROJECT-ID.staging.raw_sales`)
       ) < 1, 'PASS', 'FAIL'),
       CURRENT_TIMESTAMP();
```

Concepts: `UNION ALL` stacks results with matching column counts and types.
`LEFT JOIN ... WHERE right.key IS NULL` is the **anti-join** — the standard way
to find "rows in A with no match in B". Memorize that one.

Check 6 is the one that impresses people: it proves your pipeline neither lost
nor duplicated money. The `checked_at` timestamp turns this into a real audit
log you can trend over time.

---

## Step 8 — The cost/performance optimization (1-1.5 hours)

**This is the step BigQuery makes genuinely better than a local database.** On a
laptop you can only report seconds, which vary with whatever else is running. On
BigQuery you report **bytes processed** — a precise, reproducible number that is
also literally the bill. Analysts who talk in bytes scanned sound like they have
worked on a cloud warehouse, because that is the vocabulary of the job.

### 8a. See the cost before you run anything

In the BigQuery editor, type a query and look at the **top-right validator**: it
shows "This query will process X MB when run" *before* execution, for free. Get
in the habit of reading it every single time.

From the CLI, the same thing is a dry run:

```powershell
bq query --use_legacy_sql=false --dry_run "SELECT * FROM \`YOUR-PROJECT-ID.mart.fct_weekly_sales\`"
```

### 8b. Measure the baseline

First, prove the point about `SELECT *`. Run the validator on these two:

```sql
SELECT * FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales`;
```

```sql
SELECT store_id, weekly_sales FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales`;
```

The second scans a fraction of the first. BigQuery is **columnar**: it reads
only the columns you name, so every unnecessary column in your SELECT is money.
This is the single most important BigQuery habit, and it is why `SELECT *` is a
bad reflex there even though it's harmless on a laptop.

### 8c. Prove the partitioning works

```sql
-- Filtered to one quarter. Because the table is PARTITION BY month, BigQuery
-- reads only three monthly partitions instead of all 36.
SELECT store_id, SUM(weekly_sales) AS sales
FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales`
WHERE week_date BETWEEN DATE '2011-01-01' AND DATE '2011-03-31'
GROUP BY store_id;
```

Note the bytes. Now build an unpartitioned copy and run the identical query
against it:

```sql
CREATE OR REPLACE TABLE `YOUR-PROJECT-ID.mart.fct_weekly_sales_noparts` AS
SELECT * FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales`;
```

Same filtered query, `_noparts` table, note the bytes. The partitioned version
should read dramatically less. **That ratio is your headline number.**

A caveat worth writing down, because it shows depth: partition pruning only
works when the filter is on the partitioning column and uses a literal or
constant. Wrap it in a function — `WHERE EXTRACT(YEAR FROM week_date) = 2011` —
and pruning is defeated, so the query scans everything. Try both and record the
difference; it's a great thing to have an answer ready for.

### 8d. Add a pre-aggregated table

The fix a real analyst applies when a dashboard is slow — a small summary table
the BI tool hits instead of the fact table.

```sql
CREATE OR REPLACE TABLE `YOUR-PROJECT-ID.mart.agg_store_month` AS
SELECT
    f.store_id,
    d.year,
    d.month,
    SUM(f.weekly_sales)   AS sales,
    SUM(f.total_markdown) AS markdown,
    COUNT(*)              AS week_count
FROM `YOUR-PROJECT-ID.mart.fct_weekly_sales` f
JOIN `YOUR-PROJECT-ID.mart.dim_date` d ON f.week_date = d.date_key
GROUP BY f.store_id, d.year, d.month;
```

Compare the bytes of a store-by-month question against the fact table versus
against this aggregate.

### 8e. Read the execution details

Run a query, then open the **Execution Details** tab (and **Execution Graph**).
You'll see the stages, how many rows moved between them, and where the time
went. Look for the big row-count drops — a filter that eliminates most rows
early is a fast query; one that carries rows through to the end is a slow one.

### 8f. Write it up

`docs/performance.md` gets a table: query, bytes processed, elapsed time, and
what changed. Then one paragraph on the **trade-offs you accepted** — the
aggregate must be rebuilt whenever the fact table changes, so you traded
freshness for cost; clustering adds work at write time to save it at read time.
Stating the trade-off, not just the speedup, is what reads as experienced.

### BigQuery cost rules worth internalizing

1. Never `SELECT *` on a large table — columnar storage bills by column.
2. Filter on the partitioning column, with a literal, to get pruning.
3. `LIMIT` does **not** reduce bytes scanned. It limits what you see, not what
   is read. Nearly everyone gets this wrong at first.
4. Read the validator estimate before running.
5. Preview a table with the **Preview** tab, which is free, not with a query.

Point 3 is a great thing to say out loud in an interview.

---

## Step 9 — Make the pipeline one command (45 min)

Put your project ID in one place so the scripts aren't littered with it. Create
`run_pipeline.ps1`:

```powershell
$PROJECT = "YOUR-PROJECT-ID"

$files = @(
  "sql/bigquery/01_staging.sql",
  "sql/bigquery/02_dimensions.sql",
  "sql/bigquery/03_facts.sql",
  "sql/bigquery/04_aggregates.sql",
  "sql/bigquery/05_quality_checks.sql"
)

foreach ($f in $files) {
    Write-Host "Running $f"
    (Get-Content $f -Raw) -replace '\$\{PROJECT\}', $PROJECT |
        bq query --use_legacy_sql=false --nouse_cache
    if ($LASTEXITCODE -ne 0) { throw "Failed on $f" }
}

Write-Host "Pipeline complete. Quality check results:"
bq query --use_legacy_sql=false "SELECT * FROM ``$PROJECT.mart.dq_results`` ORDER BY status, check_name"
```

Then write `${PROJECT}` instead of the literal ID in your .sql files, and the
whole warehouse rebuilds with:

```powershell
./run_pipeline.ps1
```

That one command is your Layer 2/3 refresh step, it's what you point at when the
interview turns to automation, and the `throw` on failure means a broken step
stops the run instead of quietly corrupting the mart.

---

## Step 10 — Connect the BI tools (30 min, bridges to Layer 2/3)

Worth confirming now rather than discovering a problem in three weeks.

**Power BI:** Get Data → Google BigQuery → sign in with the same Google account
→ pick your project → `mart` dataset. Choose **Import** mode, not DirectQuery —
import pulls the data into the .pbix once, so your dashboard stays free and
fast; DirectQuery sends a BigQuery query on every click, which burns quota and
is genuinely how people blow through their sandbox limit. Point it at
`agg_store_month` and the dimensions, not the raw fact table.

**Tableau:** Connect → To a Server → Google BigQuery → OAuth sign-in → project →
`mart`. Use an **Extract**, not Live, for the same reason.

That Import-vs-DirectQuery reasoning is a strong thing to have in your README.

---

## What to commit

```
retail-analytics/
  README.md                       <- grain, model diagram, findings, how to run
  data/raw/                       <- gitignored; document where to get the CSVs
  sql/
    duckdb/
      00_profile.sql              <- the exploration from step 2
    bigquery/
      01_staging.sql
      02_dimensions.sql
      03_facts.sql
      04_aggregates.sql
      05_quality_checks.sql
      analysis/
        sales_by_store_type.sql
        sales_per_sqft.sql
        rolling_4wk_trend.sql
        wow_yoy_comps.sql
        abc_classification.sql
        markdown_effectiveness.sql
  docs/
    data-profile.md
    performance.md                <- the bytes-scanned table; your best artifact
    data-dictionary.md
  load_raw.ps1                    <- the bq load commands from step 3
  run_pipeline.ps1
```

Never commit credentials or a service-account JSON key. The sandbox uses your
own OAuth login via `gcloud auth login`, so there's no key to leak — say so in
the README.

Comment every analysis query with two lines at the top: the business question it
answers, and the grain of its output. That alone puts your repo ahead of most
portfolios.

---

## The nine things to actually learn here

Six are SQL fundamentals; three are BigQuery-specific, and those three are what
make this project say "cloud warehouse" rather than "local database."

**SQL:**
1. **Grain** — know what one row means; verify with
   `GROUP BY ... HAVING COUNT(*) > 1`.
2. **CTEs** — build queries as named steps, never nested subqueries.
3. **Window functions** — `OVER (PARTITION BY ... ORDER BY ...)` for running
   totals, rolling averages, and `LAG()` comparisons.
4. **Conditional aggregation** — `SUM/AVG(IF(cond, col, NULL))` to pivot and to
   compare cohorts side by side.
5. **Anti-join** — `LEFT JOIN ... WHERE b.key IS NULL` to find missing matches.
6. **Reconcile after every join** — row counts and sums, before vs. after.

**BigQuery:**
7. **Columnar billing** — you pay per column read, so name your columns and
   never `SELECT *`; `LIMIT` does not reduce bytes scanned.
8. **Partitioning and clustering** — the cost lever, and it only prunes when you
   filter the partitioning column with a literal.
9. **Dry run before you run** — the validator estimate is free; read it every
   time.

---

## Dialect differences, for reference

If you prototype in DuckDB and promote to BigQuery, these are the things that
will actually bite you:

| Concept | DuckDB / Postgres | BigQuery |
|---|---|---|
| Table reference | `schema.table` | `` `project.dataset.table` `` (backticks) |
| Date parts | `year(d)`, `month(d)` | `EXTRACT(YEAR FROM d)` |
| Date range | `generate_series(...)` | `GENERATE_DATE_ARRAY(...)` + `UNNEST` |
| String concat | `a \|\| b` | `CONCAT(a, b)` |
| Safe division | `a / nullif(b, 0)` | `SAFE_DIVIDE(a, b)` |
| Conditional count | `count(CASE WHEN c THEN 1 END)` | `COUNTIF(c)` |
| Two-branch CASE | `CASE WHEN c THEN a ELSE b END` | `IF(c, a, b)` |
| Cast that may fail | `try_cast(x AS INT)` | `SAFE_CAST(x AS INT64)` |
| Integer type | `INTEGER`, `BIGINT` | `INT64` only |
| Float type | `DOUBLE`, `REAL` | `FLOAT64` only |
| Performance lever | indexes | partitioning + clustering |
| Performance metric | elapsed time | bytes processed |

Both are ANSI-ish, so your joins, CTEs, window functions and aggregates are
identical. The differences are at the edges — but these edges are exactly where
a copy-pasted DuckDB query fails in BigQuery.

---

## Where to learn the syntax as you go

- **select-star-sql.vercel.app** — free, interactive, ~2 hours, the best SQL intro
- **pgexercises.com** — join and aggregation drills with answers
- **Google's BigQuery docs** — read the pages on partitioned tables and on
  controlling query costs; they are short and directly useful here
- **Window functions:** read the BigQuery "Window function calls" reference
  once, then come back to step 6c and it will click

Do the steps in order and look up syntax when you hit it. Learning SQL by
building this is far more durable than finishing a course first.
