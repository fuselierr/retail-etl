-- Staging: data/raw/train.csv (Sample Superstore) loaded as-is, with types
-- fixed and columns renamed. Same grain as the source: one row per order line.
-- No joins, no filters, no derived business metrics. 9,800 rows in, 9,800 out.
-- Findings referenced below are documented in docs/data-profile.md.

CREATE SCHEMA IF NOT EXISTS staging;

CREATE OR REPLACE TABLE staging.stg_order_lines AS
SELECT
    CAST("Row ID" AS INTEGER)                   AS row_id,
    "Order ID"                                  AS order_id,

    -- F-8: source dates are DD/MM/YYYY. Parsed explicitly, never autodetected:
    -- month-first parsing would read 08/11/2017 as 8 Aug instead of 11 Nov and
    -- corrupt every date in the set without raising an error.
    strptime("Order Date", '%d/%m/%Y')::DATE     AS order_date,
    strptime("Ship Date",  '%d/%m/%Y')::DATE     AS ship_date,

    "Ship Mode"                                 AS ship_mode,
    "Customer ID"                               AS customer_id,
    "Customer Name"                             AS customer_name,
    Segment                                     AS segment,
    Country                                     AS country,
    City                                        AS city,
    State                                       AS state,

    -- F-3: 429 rows arrived with 4-character ZIPs, having lost a leading zero
    -- to numeric type inference upstream. Kept as text and re-padded to 5 so
    -- map visuals can geocode. F-2: 11 Burlington VT rows are NULL at source
    -- and stay NULL -- LPAD leaves them alone rather than inventing '00000'.
    LPAD("Postal Code", 5, '0')                 AS postal_code,

    Region                                      AS region,
    "Product ID"                                AS product_id,
    Category                                    AS category,
    "Sub-Category"                              AS sub_category,
    "Product Name"                              AS product_name,
    -- F-9: 3,931 rows carry 3-4 decimal places. Casting to DECIMAL(12,2) here
    -- rounds each row and drifts the total by $0.19, breaking reconciliation.
    -- Full source precision is preserved; round at presentation time instead.
    CAST(Sales AS DECIMAL(14,4))                AS sales
FROM read_csv(
    'data/raw/train.csv',
    header = true,
    all_varchar = true   -- read everything as text, then cast deliberately above
);

-- Load assertions: staging must be a faithful copy of the source.
SELECT
    (SELECT count(*) FROM staging.stg_order_lines)                      AS staged_rows,
    (SELECT count(*) FROM read_csv('data/raw/train.csv', header = true)) AS source_rows,
    (SELECT round(sum(sales), 2) FROM staging.stg_order_lines)          AS staged_sales,
    (SELECT count(*) FROM staging.stg_order_lines WHERE order_date IS NULL) AS unparsed_dates,
    (SELECT count(*) FROM staging.stg_order_lines WHERE length(postal_code) <> 5
                                                    AND postal_code IS NOT NULL) AS bad_postal_len;
