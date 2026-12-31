-- Flame graphs for every tool: turn DuckDB's query profiles into stacks, compare two sets of stacks, and draw either as one web page.
-- This file is all of it. It needs DuckDB 2.0 and no extension: .read flame/flame.sql. See docs/FLAME.md.
--
-- Stacks have one shape, whoever made them (perf, py-spy, DuckDB):
--   observed_at TIMESTAMPTZ, source VARCHAR, profile VARCHAR, stack VARCHAR ('outer;inner'), samples BIGINT
-- `profile` names what was profiled, such as a query or a route. Each different `observed_at` of a profile is one round of it.

-- How the operators of a DuckDB plan read to a person. An operator that is not here keeps its own name.
CREATE OR REPLACE VIEW flame_operator_words AS
SELECT unnest(operators) AS operator, words
FROM (SELECT unnest([
    {words: 'Work out columns', operators: ['PROJECTION']},
    {words: 'Filter', operators: ['FILTER']},
    {words: 'Group', operators: ['HASH_GROUP_BY', 'PERFECT_HASH_GROUP_BY', 'PARTITIONED_AGGREGATE', 'UNGROUPED_AGGREGATE', 'STREAMING_GROUP_BY']},
    {words: 'Rank or number rows', operators: ['WINDOW', 'STREAMING_WINDOW']},
    {words: 'Sort', operators: ['ORDER_BY', 'TOP_N']},
    {words: 'Unpack lists', operators: ['UNNEST']},
    {words: 'Pair every row with every row', operators: ['CROSS_PRODUCT']},
    {words: 'Join by comparing pairs', operators: ['NESTED_LOOP_JOIN', 'BLOCKWISE_NL_JOIN', 'PIECEWISE_MERGE_JOIN', 'IE_JOIN']},
    {words: 'Keep the rows of a step', operators: ['CTE', 'RECURSIVE_CTE']},
    {words: 'Read a short list', operators: ['COLUMN_DATA_SCAN']},
    {words: 'Write rows', operators: ['CREATE_TABLE_AS', 'BATCH_CREATE_TABLE_AS', 'INSERT', 'BATCH_INSERT', 'UPDATE', 'DELETE', 'MERGE_INTO']},
    {words: 'Write a file', operators: ['COPY_TO_FILE', 'BATCH_COPY_TO_FILE']},
    {words: 'Hand over the answer', operators: ['RESULT_COLLECTOR', 'EXPLAIN_ANALYZE']}
], recursive := true));

-- Stacks of query profiles, in microseconds. `plans` names a table with `observed_at`, `profile` and `plan`: the text of EXPLAIN (ANALYZE, FORMAT json), or
-- of a file that DuckDB wrote with SET enable_profiling = 'json'. A named step of the SQL (WITH near AS …) becomes the frame `step near`, with the work done
-- for it inside. DuckDB merges some steps into what uses them; their work is under `outside the named steps`. A stack holds names of
-- steps, tables and columns, and never SQL text or values.
CREATE OR REPLACE MACRO query_stacks(plans) AS TABLE
WITH profiles AS (
    -- Without its spaces: json_tree copies what is inside every node, and in a deep plan nearly all of that is indentation.
    SELECT row_number() OVER () AS plan_id, observed_at, profile::VARCHAR AS profile, json(plan) AS plan FROM query_table(plans)
), stages AS (
    SELECT plan_id, unnest(from_json(plan, '{"query":{"total_time":"DOUBLE"},"parser":{"total_time":"DOUBLE"},"planner":{"total_time":"DOUBLE"},"physical_planner":{"total_time":"DOUBLE"},"optimizer":"MAP(VARCHAR, DOUBLE)"}')) FROM profiles
), nodes AS (
    SELECT p.plan_id, t.fullkey AS place, unnest(from_json(t.value, '{"type":"VARCHAR","timing":"DOUBLE","extra_info":{"CTE Name":"VARCHAR","Table Index":"VARCHAR","CTE Index":"VARCHAR","Table":"VARCHAR","Function":"VARCHAR","Conditions":"JSON"}}'), recursive := true)
    FROM profiles p CROSS JOIN json_tree(json_extract(p.plan, '$.operator')) t
    WHERE t.type = 'OBJECT' AND t.key <> 'extra_info' AND NOT contains(t.fullkey, '.extra_info')
), steps AS (
    -- The first child of a CTE is the step, and the second is all that comes after it. Both children of a recursive one are the step.
    -- DuckDB makes some of its own while it takes subqueries apart; those start with __.
    SELECT plan_id, place, "CTE Name" AS step, "Table Index" AS step_index, concat(place, CASE type WHEN 'CTE' THEN '.children[0]' ELSE '.children' END) AS inside
    FROM nodes WHERE "CTE Name" IS NOT NULL AND NOT starts_with("CTE Name", '__')
), step_names AS (
    SELECT plan_id, step_index, min(step) AS step FROM steps GROUP BY ALL
), nested AS (
    -- A recursive step that is read twice is a CTE around a RECURSIVE_CTE of the same name: one frame.
    SELECT n.plan_id, n.place, s.step, min(length(s.place)) AS outermost
    FROM nodes n JOIN steps s ON n.plan_id = s.plan_id AND CASE WHEN n.place = s.place THEN true ELSE starts_with(n.place, s.inside) END
    GROUP BY ALL
), step_frames AS (
    SELECT plan_id, place, list(concat('step ', step) ORDER BY outermost) AS frames FROM nested GROUP BY ALL
), named AS (
    SELECT n.plan_id, n.timing AS seconds, coalesce(f.frames, ['outside the named steps']) AS frames,
           CASE WHEN n."CTE Index" IS NOT NULL THEN concat('Read ', coalesce('step ' || r.step, 'rows DuckDB kept'))
                WHEN n."Table" IS NOT NULL THEN concat('Read ', replace(replace(n."Table", 'memory.', ''), 'main.', ''))
                WHEN n.type = 'TABLE_SCAN' THEN concat('Read ', lower(n."Function"))
                WHEN n.type = 'HASH_JOIN' THEN concat('Join on ', coalesce(nullif(regexp_extract(n."Conditions" ->> '$', '^([A-Za-z_]\w*) (=|IS NOT DISTINCT FROM) [A-Za-z_]\w*$', 1), ''), 'a calculated key'))
                ELSE coalesce(w.words, n.type) END AS frame
    FROM nodes n LEFT JOIN step_frames f USING (plan_id, place)
    LEFT JOIN step_names r ON r.plan_id = n.plan_id AND r.step_index = n."CTE Index"
    LEFT JOIN flame_operator_words w ON w.operator = n.type
), passes AS (
    SELECT plan_id, unnest(map_entries(optimizer), recursive := true) FROM stages
), told AS (
    SELECT plan_id, list_concat(['Running'], frames, [frame]) AS frames, seconds FROM named
    UNION ALL SELECT plan_id, ['Planning', 'Read the text'], parser.total_time FROM stages
    UNION ALL SELECT plan_id, ['Planning', 'Names, types and macros'], planner.total_time FROM stages
    UNION ALL SELECT plan_id, ['Planning', 'Look for a better plan', replace(key, '_', ' ')], value FROM passes WHERE key <> 'total_time'
    UNION ALL SELECT plan_id, ['Planning', 'Look for a better plan'], sum(CASE key WHEN 'total_time' THEN value ELSE -value END) FROM passes GROUP BY plan_id
    UNION ALL SELECT plan_id, ['Planning', 'Choose how to run it'], physical_planner.total_time FROM stages
), everything AS (
    FROM told
    -- With several threads the parts can be more than the time on the clock, and then nothing is left.
    UNION ALL SELECT s.plan_id, ['Not broken down'], s.query.total_time - t.seconds FROM stages s JOIN (SELECT plan_id, sum(seconds) AS seconds FROM told GROUP BY plan_id) t USING (plan_id)
)
SELECT p.observed_at, 'duckdb' AS source, p.profile, array_to_string(list_transform(e.frames, lambda f: replace(f, ';', ',')), ';') AS stack, round(1e6 * sum(e.seconds))::BIGINT AS samples
FROM everything e JOIN profiles p USING (plan_id)
GROUP BY ALL HAVING samples > 0;

-- The stacks of one table with the rounds of each profile numbered, the newest first. Only as many rounds count as every profile has.
CREATE OR REPLACE MACRO flame_rounds(stacks) AS TABLE
WITH numbered AS (
    SELECT profile, list_concat([profile], string_split(stack, ';')) AS frames, samples, dense_rank() OVER (PARTITION BY profile ORDER BY observed_at DESC) AS round_no FROM query_table(stacks)
), counted AS (
    SELECT min(rounds) AS rounds FROM (SELECT max(round_no) AS rounds FROM numbered GROUP BY profile)
)
SELECT n.frames, n.round_no, c.rounds, sum(n.samples) AS samples FROM numbered n JOIN counted c ON n.round_no <= c.rounds GROUP BY ALL;

-- One row for each bar: the mean of its rounds, `total` with what is inside it and `own` without.
CREATE OR REPLACE MACRO flame_bars(stacks) AS TABLE
SELECT frames[:depth] AS bar, sum(samples) / max(rounds) AS total, coalesce(sum(samples) FILTER (depth = len(frames)), 0) / max(rounds) AS own
FROM flame_rounds(stacks) CROSS JOIN UNNEST(range(1, len(frames) + 1)) u(depth)
GROUP BY ALL;

-- One row for each bar that is on either side. `verdict` is `more` or `less` only when every round of one side is beyond every round of the other and the
-- means differ by more than a tenth of the bar and a hundredth of everything. With 4 rounds a side, chance alone does the first in about 1 bar of 35. Fewer rounds say `too few rounds`.
CREATE OR REPLACE MACRO flame_changes(stacks, against) AS TABLE
WITH sides AS (
    SELECT 'after' AS side, * FROM flame_rounds(stacks) UNION ALL SELECT 'before', * FROM flame_rounds(against)
), side_rounds AS (
    SELECT side, max(rounds) AS rounds FROM sides GROUP BY side
), bar_rounds AS (
    SELECT side, frames[:depth] AS bar, round_no, sum(samples) AS samples FROM sides CROSS JOIN UNNEST(range(1, len(frames) + 1)) u(depth) GROUP BY ALL
), bars AS (
    SELECT DISTINCT bar FROM bar_rounds
), filled AS (          -- a round without the bar spent nothing in it
    SELECT b.bar, r.side, r.rounds, coalesce(s.samples, 0) AS samples
    FROM bars b CROSS JOIN side_rounds r CROSS JOIN UNNEST(range(1, r.rounds + 1)) u(round_no) LEFT JOIN bar_rounds s USING (bar, side, round_no)
), compared AS (
    SELECT bar, avg(samples) FILTER (side = 'before') AS before, avg(samples) FILTER (side = 'after') AS after, min(rounds) AS rounds,
           min(samples) FILTER (side = 'after') > max(samples) FILTER (side = 'before') AS above, max(samples) FILTER (side = 'after') < min(samples) FILTER (side = 'before') AS below
    FROM filled GROUP BY bar
), whole AS (
    SELECT sum(before) AS everything FROM compared WHERE len(bar) = 1
)
SELECT array_to_string(bar, ';') AS bar, len(bar) AS depth, before, after, after - before AS difference,
       CASE WHEN rounds < 4 THEN 'too few rounds' WHEN abs(after - before) <= greatest(0.1 * before, 0.01 * everything) THEN 'no clear change' WHEN above THEN 'more' WHEN below THEN 'less' ELSE 'no clear change' END AS verdict
FROM compared CROSS JOIN whole;

-- The page, with {{DATA}} where the stacks go.
CREATE OR REPLACE MACRO flame_html() AS $flame$<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Flame graph</title>
<style>
:root { color-scheme: light dark; --page: light-dark(#f9f9f9, #0b0b0b); --card: light-dark(#fff, #191919); --ink: light-dark(#191919, #efefef); --quiet: light-dark(#5f5f5f, #a3a3a3);
  --line: light-dark(#d9d9d9, #3a3a3a); --frame: light-dark(#e2e2e2, #343434); --plan: light-dark(#f5a274, #a34d17); --run: light-dark(#8fbdf2, #245f9f); --rest: light-dark(#cfcfcf, #4d4d4d);
  --slower: light-dark(#f19a9a, #9c3434); --faster: light-dark(#8fbdf2, #245f9f) }
* { box-sizing: border-box }
body { margin: 0; background: var(--page); color: var(--ink); font: 16px/1.5 system-ui, sans-serif }
main { max-width: 1200px; margin: auto; padding: 24px 16px 48px }
h1 { font-size: 22px; margin: 0 0 4px } h2 { font-size: 18px; margin: 0; overflow-wrap: anywhere }
p { margin: 0 0 12px; max-width: 75ch } .quiet { color: var(--quiet) }
#key { display: flex; flex-wrap: wrap; gap: 4px 16px; font-size: 14px; margin: 12px 0 8px } #key i { display: inline-block; width: 12px; height: 12px; border-radius: 3px; margin-right: 6px }
#graph { position: relative; margin-bottom: 20px }
button { font: inherit; color: inherit; cursor: pointer } button:focus-visible { outline: 3px solid var(--ink); outline-offset: 1px }
#graph button { position: absolute; height: 30px; padding: 0 6px; border: 0; border-right: 1px solid var(--page); border-radius: 3px; overflow: hidden; white-space: nowrap; text-overflow: ellipsis; text-align: left; font-size: 13px }
#graph button.thin { padding: 0 } #graph button[aria-current] { box-shadow: inset 0 0 0 2px var(--ink) }
section { background: var(--card); border: 1px solid var(--line); border-radius: 10px; padding: 16px }
ol { list-style: none; margin: 8px 0 0; padding: 0 }
ol button { display: flex; justify-content: space-between; gap: 12px; width: 100%; min-height: 44px; align-items: center; border: 0; border-top: 1px solid var(--line); background: none; text-align: left; overflow-wrap: anywhere }
ol span + span { white-space: nowrap; font-variant-numeric: tabular-nums; color: var(--quiet) }
</style>
<main>
<h1 id="title"></h1>
<p class="quiet">The wider a bar, the more it took. What is below a bar happened inside it, the widest first. Tap a bar to look inside, and one above it to go back.</p>
<div id="key"></div>
<div id="graph"></div>
<section aria-live="polite"><h2 id="name"></h2><p id="amount"></p><ol id="inside"></ol></section>
</main>
<script id="data" type="application/json">{{DATA}}</script>
<script>
const D = JSON.parse(document.getElementById('data').textContent), $ = id => document.getElementById(id), ROW = 32, compared = D.against_rounds > 0;
const make = (tag, text = '') => Object.assign(document.createElement(tag), { textContent: text }), mean = all => all.length ? all.reduce((a, b) => a + b, 0) / all.length : 0;
const amount = n => D.unit !== 'microseconds' ? `${Math.round(n).toLocaleString('en-US')} ${D.unit}` : n >= 1e6 ? `${(n / 1e6).toFixed(2)} s` : n >= 1e4 ? `${Math.round(n / 1e3)} ms` : n >= 100 ? `${(n / 1e3).toFixed(1)} ms` : `${Math.round(n)} µs`;
const node = (name, up) => ({ name, up, below: new Map(), after: Array(D.rounds).fill(0), before: Array(D.against_rounds).fill(0) });
const root = node('Everything', null);
for (const stack of D.stacks) stack.frames = stack.frames.map(n => D.names[n]);
for (const stack of D.stacks) {
  let at = root;
  const add = () => { stack.after.forEach((n, i) => at.after[i] += n); stack.before.forEach((n, i) => at.before[i] += n) };
  add();
  for (const name of stack.frames) { if (!at.below.has(name)) at.below.set(name, node(name, at)); at = at.below.get(name); add() }
}
const now = n => mean(n.after), was = n => mean(n.before), inOrder = n => [...n.below.values()].sort((a, b) => now(b) - now(a)), line = n => n.up ? [...line(n.up), n] : [n];
// The same rule as flame_changes(): every round of one side is beyond every round of the other, by more than a tenth of the bar and a hundredth of everything, and there are enough rounds to mean it.
const change = n => { const by = now(n) - was(n); return Math.min(D.rounds, D.against_rounds) >= 4 && (Math.min(...n.after) > Math.max(...n.before) || Math.max(...n.after) < Math.min(...n.before)) && Math.abs(by) > Math.max(0.1 * was(n), 0.01 * was(root)) ? by : 0 };
const query = D.stacks.some(s => s.frames.includes('Running'));
const kind = n => { const names = line(n).map(a => a.name); return names.includes('Planning') ? 'plan' : names.includes('Running') ? 'run' : names.includes('Not broken down') ? 'rest' : 'frame' };
const hue = name => { let h = 7; for (const c of name.replace(/^(\w+::)*?(\w+)(::|\().*$/, '$2')) h = (h * 31 + c.charCodeAt(0)) % 360; return h };
const colour = n => compared ? { 1: 'var(--slower)', '-1': 'var(--faster)', 0: 'var(--frame)' }[Math.sign(change(n))] : query || !n.up ? `var(--${kind(n)})` : `light-dark(hsl(${hue(n.name)} 65% 80%), hsl(${hue(n.name)} 35% 30%))`;
const moved = n => !compared ? '' : change(n) ? `, ${amount(Math.abs(change(n)))} ${change(n) > 0 ? 'more' : 'less'} than before (${amount(was(n))})` : `, before ${amount(was(n))}`;
let chosen = root;
function draw() {
  const wide = $('graph').clientWidth, above = line(chosen), bars = [];
  let deepest = above.length;
  const bar = (n, level, left, width) => {
    const b = make('button', width > 26 ? n.name : '');
    b.style.cssText = `top:${level * ROW}px;left:${left}px;width:${width}px;background:${colour(n)}`; b.title = `${n.name}: ${amount(now(n))}${moved(n)}`; b.setAttribute('aria-label', b.title);
    if (width <= 26) { b.className = 'thin'; b.tabIndex = -1 }
    if (n === chosen) b.setAttribute('aria-current', 'true');
    b.onclick = () => { choose(n); $('graph').querySelector('[aria-current]').focus({ preventScroll: true }) }; bars.push(b)
  };
  const spread = (n, level, left, width) => { for (const c of inOrder(n)) { const w = width * now(c) / Math.max(now(n), 1e-9); if (w < 1.5) break; bar(c, level, left, w); deepest = Math.max(deepest, level + 1); spread(c, level + 1, left, w); left += w } };
  above.forEach((n, level) => bar(n, level, 0, wide)); spread(chosen, above.length, 0, wide);
  $('graph').style.height = `${deepest * ROW}px`; $('graph').replaceChildren(...bars)
}
function choose(n) {
  chosen = n; draw();
  $('name').textContent = n.name; $('amount').textContent = `${amount(now(n))}, ${(100 * now(n) / Math.max(now(root), 1e-9)).toFixed(1)}% of everything${moved(n)}`;
  const parts = inOrder(n); if (compared) parts.sort((a, b) => Math.abs(change(b)) - Math.abs(change(a)) || now(b) - now(a));
  $('inside').replaceChildren(...parts.slice(0, 15).map(c => { const i = make('li'), b = make('button'); b.append(make('span', c.name), make('span', amount(now(c)) + (change(c) ? `, ${change(c) > 0 ? '+' : '−'}${amount(Math.abs(change(c)))}` : ''))); b.onclick = () => choose(c); i.append(b); return i }))
}
document.title = $('title').textContent = D.title;
$('key').replaceChildren(...(compared ? [['slower', 'More than before'], ['faster', 'Less than before'], ['frame', 'No clear change']] : query ? [['plan', 'Planning the SQL'], ['run', 'Running it'], ['rest', 'Not broken down by DuckDB']] : []).map(([c, text]) => { const s = make('span'), i = make('i'); i.style.background = `var(--${c})`; s.append(i, text); return s }));
if (compared && Math.min(D.rounds, D.against_rounds) < 4) $('key').append(make('span', 'Too few rounds to tell a change from chance: measure each side at least 4 times.'));
new ResizeObserver(draw).observe($('graph').parentElement); choose(root);
</script>
</html>
$flame$;

-- One web page that needs nothing else, in the column `html`. `against` names a table of stacks from before a change. `unit` is what `samples` counts.
CREATE OR REPLACE MACRO flame_page(stacks, title := 'Where the time goes', against := NULL, unit := 'microseconds') AS TABLE
WITH sides AS (
    SELECT 'after' AS side, * FROM flame_rounds(stacks) UNION ALL SELECT 'before', * FROM flame_rounds(coalesce(against, stacks)) WHERE against IS NOT NULL
), side_rounds AS (
    SELECT coalesce(max(rounds) FILTER (side = 'after'), 0) AS after_rounds, coalesce(max(rounds) FILTER (side = 'before'), 0) AS before_rounds FROM sides
), stack_maps AS (
    SELECT frames, coalesce(map_from_entries(list((round_no, samples)) FILTER (side = 'after')), MAP {}) AS after, coalesce(map_from_entries(list((round_no, samples)) FILTER (side = 'before')), MAP {}) AS before FROM sides GROUP BY frames
), names AS (       -- a name is on the page once: the stacks of a profiler say the same ones thousands of times
    SELECT name, row_number() OVER (ORDER BY name) - 1 AS name_id FROM (SELECT DISTINCT unnest(frames) AS name FROM sides)
), stack_ids AS (
    SELECT s.frames, list(n.name_id ORDER BY s.depth) AS frame_ids
    FROM (SELECT frames, unnest(frames) AS name, generate_subscripts(frames, 1) AS depth FROM stack_maps) s JOIN names n USING (name) GROUP BY s.frames
), name_list AS (
    SELECT coalesce(list(name ORDER BY name_id), []) AS names FROM names
), page_data AS (
    SELECT to_json({title: title, unit: unit, rounds: max(r.after_rounds), against_rounds: max(r.before_rounds), names: max(l.names), stacks: coalesce(list({
               frames: i.frame_ids, after: list_transform(range(1, after_rounds + 1), lambda n: coalesce(after[n], 0)), before: list_transform(range(1, before_rounds + 1), lambda n: coalesce(before[n], 0))} ORDER BY m.frames) FILTER (m.frames IS NOT NULL), [])}) AS data
    FROM side_rounds r CROSS JOIN name_list l LEFT JOIN (stack_maps m JOIN stack_ids i USING (frames)) ON true
)
SELECT replace(flame_html(), '{{DATA}}', replace(data::VARCHAR, '<', '\u003c')) AS html FROM page_data;
