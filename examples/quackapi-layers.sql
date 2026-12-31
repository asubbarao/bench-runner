-- For a setup whose servers are Quackapi: what each part of a request looks like in a stack, so that flame graphs are coloured. A setup reads this file
-- with .read ../quackapi-layers.sql, a path from its own folder. Where two rules match one function, the later rule wins.
CREATE OR REPLACE VIEW project_layers AS
SELECT UNNEST([
    {layer: 'http', frame: '(Httplib|httplib)'},
    {layer: 'quackapi', frame: '(QuackapiHttpServer::|duckdb::Quackapi)'},
    {layer: 'json', frame: '(RowWriter|yyjson|JsonWrit)'},
    {layer: 'start and end query', frame: 'duckdb::(ClientContext::|TransactionContext::|QueryResult::|PreparedStatement::)'},
    {layer: 'open and close connection', frame: 'duckdb::(Connection::~?Connection|ClientContext::~?ClientContext|ClientContext::Destroy|ClientData::)'},
    {layer: 'parse', frame: 'duckdb::(Parser::|ParseIterator::|StatementIterator::|ClientContext::ParseStatements)'},
    {layer: 'bind', frame: 'duckdb::(Binder::|Planner::)'},
    {layer: 'optimize', frame: 'duckdb::(Optimizer::|Planner::Optimize)'},
    {layer: 'physical plan', frame: 'duckdb::PhysicalPlanGenerator::'},
    {layer: 'execute', frame: 'duckdb::(Executor::|ExecutorTask::|PipelineTask::|PipelineExecutor::)'},
    {layer: 'postgres client', frame: '(^PQ|^pq|duckdb::(anon::)?Postgres|QuackapiPostgres)'}
], recursive := true);

-- The layers in groups, for people.
CREATE OR REPLACE VIEW project_layer_groups AS
SELECT UNNEST([
    {place: 1, title: 'Plan the query', css: 'plan', layers: ['parse', 'bind', 'optimize', 'physical plan']},
    {place: 2, title: 'Run the query', css: 'run', layers: ['execute']},
    {place: 3, title: 'Talk to Postgres', css: 'database', layers: ['postgres client']},
    {place: 4, title: 'Open connection, start and end query', css: 'session', layers: ['start and end query', 'open and close connection']},
    {place: 5, title: 'HTTP and JSON', css: 'web', layers: ['http', 'quackapi', 'json']},
    {place: 6, title: 'Other', css: 'rest', layers: ['other']}
], recursive := true);
