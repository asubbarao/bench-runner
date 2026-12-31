-- Saves the page that run.sql saves at the end of every run, for the newest run or the one named by RUN_ID: $RESULTS_DIR/dashboard.html.
-- Load after dashboard.sql.
WITH page_to_save AS (
    SELECT render('save_page.tera', {wanted_run: coalesce(getenv('RUN_ID'), ''), results_dir: getenv('RESULTS_DIR')}) AS executable_sql
), saved AS MATERIALIZED (
    SELECT array_agg(quackapi_selfdispatch(executable_sql)) AS receipts FROM page_to_save
)
SELECT CASE WHEN receipt.status <> 200 THEN error(concat('The page was not saved: ', coalesce(receipt.error, receipt.body))) END AS problem FROM saved CROSS JOIN UNNEST(receipts) AS u(receipt);
