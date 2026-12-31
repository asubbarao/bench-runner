-- Checks flame.sql on a plan small enough to add up by hand: duckdb -bail -f flame/test.sql, from the folder of the repo. It prints "flame.sql: all right".
.mode trash
.read flame/flame.sql

CREATE TABLE plans AS
SELECT TIMESTAMPTZ '2026-12-31 00:00:00+00' + to_seconds(round_no) AS observed_at, unnest(['/one', '/two']) AS profile, $plan$
{"query": {"total_time": 0.1, "sql": "SELECT secret_text"}, "parser": {"total_time": 0.001}, "planner": {"total_time": 0.002}, "physical_planner": {"total_time": 0.003},
 "optimizer": {"join_order": 0.004, "total_time": 0.005},
 "operator": [{"type": "CTE", "timing": 0.001, "extra_info": {"CTE Name": "near; by", "Table Index": "0"}, "children": [
   {"type": "TABLE_SCAN", "timing": 0.01, "extra_info": {"Table": "memory.main.homes", "Filters": "zip = 'secret_value'"}, "children": []},
   {"type": "HASH_JOIN", "timing": 0.02, "extra_info": {"Conditions": "id = id"}, "children": [
     {"type": "CTE_SCAN", "timing": 0.001, "extra_info": {"CTE Index": "0"}, "children": []},
     {"type": "RECURSIVE_CTE", "timing": 0.002, "extra_info": {"CTE Name": "walk", "Table Index": "1"}, "children": [
       {"type": "DUMMY_SCAN", "timing": 0.001, "extra_info": {}, "children": []},
       {"type": "HASH_JOIN", "timing": 0.004, "extra_info": {"Conditions": "concat(a, 'secret_salt') = b"}, "children": [
         {"type": "RECURSIVE_CTE_SCAN", "timing": 0.001, "extra_info": {"CTE Index": "1"}, "children": []}]}]},
     {"type": "CTE", "timing": 0.001, "extra_info": {"CTE Name": "__duckdb_delim_7", "Table Index": "7"}, "children": [
       {"type": "PROJECTION", "timing": 0.001, "extra_info": {}, "children": []},
       {"type": "CTE_SCAN", "timing": 0.001, "extra_info": {"CTE Index": "7"}, "children": []}]}]}]}]}$plan$ AS plan
FROM range(4) rounds(round_no);

CREATE TABLE expected AS SELECT unnest([
    {stack: 'Planning;Read the text', samples: 1000}, {stack: 'Planning;Names, types and macros', samples: 2000}, {stack: 'Planning;Choose how to run it', samples: 3000},
    {stack: 'Planning;Look for a better plan;join order', samples: 4000}, {stack: 'Planning;Look for a better plan', samples: 1000},
    {stack: 'Running;step near, by;Keep the rows of a step', samples: 1000}, {stack: 'Running;step near, by;Read homes', samples: 10000},
    {stack: 'Running;outside the named steps;Join on id', samples: 20000}, {stack: 'Running;outside the named steps;Read step near, by', samples: 1000},
    {stack: 'Running;step walk;Keep the rows of a step', samples: 2000}, {stack: 'Running;step walk;DUMMY_SCAN', samples: 1000},
    {stack: 'Running;step walk;Join on a calculated key', samples: 4000}, {stack: 'Running;step walk;Read step walk', samples: 1000},
    {stack: 'Running;outside the named steps;Keep the rows of a step', samples: 1000}, {stack: 'Running;outside the named steps;Work out columns', samples: 1000},
    {stack: 'Running;outside the named steps;Read rows DuckDB kept', samples: 1000}, {stack: 'Not broken down', samples: 46000}], recursive := true);

CREATE TABLE stacks AS FROM query_stacks('plans');
-- After a change, step walk of /two takes 9 ms more in every round, and the first round of /one is slow by chance.
CREATE TABLE changed AS SELECT * REPLACE (samples + CASE stack WHEN 'Running;step walk;Join on a calculated key' THEN CASE profile WHEN '/two' THEN 9000 ELSE 0 END
    WHEN 'Not broken down' THEN CASE WHEN profile = '/one' AND observed_at = TIMESTAMPTZ '2026-12-31 00:00:00+00' THEN 90000 ELSE 0 END ELSE 0 END AS samples) FROM stacks;
CREATE TABLE one_round AS FROM stacks WHERE observed_at = TIMESTAMPTZ '2026-12-31 00:00:00+00';
CREATE TABLE outside_text AS SELECT now() AS observed_at, 'perf' AS source, '</script><b>' AS profile, 'main;malloc' AS stack, 1 AS samples;

CREATE TABLE checks AS
SELECT 'every stack of the plan, in every round' AS what, count(e.stack) = 17 * 8 AND count(s.stack) = 17 * 8 AS holds
FROM stacks s FULL JOIN (FROM expected CROSS JOIN (SELECT DISTINCT profile, observed_at FROM plans)) e USING (profile, observed_at, stack, samples)
UNION ALL SELECT 'the parts make the whole', bool_and(samples = 100000) FROM (SELECT sum(samples) AS samples FROM stacks GROUP BY profile, observed_at)
UNION ALL SELECT 'no SQL text and no values', NOT bool_or(contains(stack, 'secret')) FROM stacks
UNION ALL SELECT 'bars hold what is inside them', max(total) = 8000 AND max(own) = 0 FROM flame_bars('stacks') WHERE bar = ['/one', 'Running', 'step walk']
UNION ALL SELECT 'only what changed in every round is told', list(bar ORDER BY bar) = ['/two;Running', '/two;Running;step walk', '/two;Running;step walk;Join on a calculated key'] FROM flame_changes('changed', 'stacks') WHERE verdict = 'more'
UNION ALL SELECT 'less, the other way round', count(bar) = 3 FROM flame_changes('stacks', 'changed') WHERE verdict = 'less'
UNION ALL SELECT 'one round is too few', bool_and(verdict = 'too few rounds') FROM flame_changes('one_round', 'stacks')
UNION ALL SELECT 'the page has both sides', contains(html, '"rounds":4,"against_rounds":4') FROM flame_page('changed', against := 'stacks')
UNION ALL SELECT 'a name cannot end the page''s data', NOT contains(html, '</script><b>') AND contains(html, '\u003c/script>') FROM flame_page('outside_text', unit := 'samples');

SELECT CASE WHEN NOT coalesce(holds, false) THEN error(concat('Does not hold: ', what)) END FROM checks;
.mode list
.headers off
SELECT 'flame.sql: all right';
