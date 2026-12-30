-- Compares two sides of anything that was measured in pairs, whoever measured it. It reads two relations and nothing else:
--   metrics       observed_at TIMESTAMPTZ, source VARCHAR, name VARCHAR, labels MAP(VARCHAR, VARCHAR), value DOUBLE     one row per number
--   metric_kinds  name VARCHAR, unit VARCHAR, kind VARCHAR, better VARCHAR ('higher', 'lower' or NULL), about VARCHAR    what a number means
--
--   FROM compare_metrics('server', 'fastapi')                     bench-runner: every server beside FastAPI, paired by repeat_no
--   FROM compare_metrics('side', 'now', pair_by := 'page')           something else, measured once per page on each side
--
-- Labels other than the side and the pair say what was measured, so only like is compared with like. Labels in `ignored_labels` describe a side and are left out.
-- `ratio` is the median over the pairs of side / baseline, and ratio_low to ratio_high its range of at least 95% certainty (a sign test: it leaves out as many of
-- the lowest and highest pairs as a fair coin allows, whatever the noise looks like). Where a value is zero or negative a ratio means nothing: then only
-- the difference is given, and it decides.
CREATE OR REPLACE MACRO median_of(sorted) AS (sorted[(len(sorted) + 1) // 2] + sorted[len(sorted) // 2 + 1]) / 2;
CREATE OR REPLACE MACRO compare_metrics(side_label, baseline_side, pair_by := 'repeat_no', ignored_labels := ['label', 'against']) AS TABLE
WITH sides AS (
    SELECT source, name, value, labels[side_label] AS side_name, labels[pair_by] AS pair_name,
           map_from_entries(list_sort(list_filter(map_entries(labels), lambda e: NOT list_contains(list_concat([side_label, pair_by], ignored_labels), e.key)))) AS subject
    FROM metrics WHERE labels[side_label] IS NOT NULL AND labels[pair_by] IS NOT NULL AND isfinite(value)
), single AS (                                  -- two values for one pair and side: a label is missing, and pairing them would be a guess
    SELECT source, name, subject, side_name, pair_name, any_value(value) AS value, count(value) AS readings FROM sides GROUP BY ALL
), pairs AS (
    SELECT s.source, s.name, s.subject, s.side_name, s.value, b.value AS baseline_value, s.value - b.value AS difference,
           CASE WHEN s.value > 0 AND b.value > 0 THEN s.value / b.value END AS ratio, greatest(s.readings, b.readings) AS readings
    FROM single s JOIN single b ON b.source = s.source AND b.name = s.name AND b.subject = s.subject AND b.pair_name = s.pair_name AND b.side_name = baseline_side
    WHERE s.side_name <> baseline_side
), lists AS (
    SELECT source, name, subject, side_name, count(difference) AS pairs, median(value) AS value, median(baseline_value) AS baseline_value, max(readings) AS readings,
           list_sort(list(difference)) AS differences, CASE WHEN count(ratio) = count(difference) THEN list_sort(list(ratio)) END AS ratios
    FROM pairs GROUP BY ALL
), ranked AS (
    SELECT *, CASE WHEN pairs > 200 THEN floor(pairs / 2 - 0.98 * sqrt(pairs))::BIGINT      -- the same to within one pair, without the long sum
                   ELSE len(list_filter(range(1, pairs // 2 + 1), lambda k: 2 * list_sum(list_transform(range(0, k),
                            lambda i: exp(lgamma(pairs + 1) - lgamma(i + 1) - lgamma(pairs - i + 1) - pairs * ln(2)))) <= 0.05)) END AS edge
    FROM lists
), judged AS (
    SELECT *, median_of(ratios) AS ratio, CASE WHEN edge > 0 THEN ratios[edge] END AS ratio_low, CASE WHEN edge > 0 THEN ratios[pairs - edge + 1] END AS ratio_high,
           median_of(differences) AS difference, CASE WHEN edge > 0 THEN differences[edge] END AS difference_low, CASE WHEN edge > 0 THEN differences[pairs - edge + 1] END AS difference_high,
           CASE WHEN edge = 0 THEN NULL WHEN coalesce(ratio_low > 1, difference_low > 0) THEN 'higher' WHEN coalesce(ratio_high < 1, difference_high < 0) THEN 'lower' ELSE 'same' END AS direction
    FROM ranked
)
SELECT j.source, j.name, j.subject, j.side_name AS side, baseline_side AS against, pairs, j.value, baseline_value, ratio, ratio_low, ratio_high, difference, difference_low, difference_high,
       CASE WHEN readings > 1 THEN 'several values per pair' WHEN direction IS NULL THEN 'too few pairs' WHEN direction = 'same' THEN 'too close to call'
            WHEN k.better IS NULL THEN direction WHEN k.better = direction THEN 'better' ELSE 'worse' END AS verdict,
       k.unit, k.better, k.about
FROM judged j LEFT JOIN metric_kinds k USING (name);
