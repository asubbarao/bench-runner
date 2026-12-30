-- What a setup folder may leave out, and the two macros it may use. Loaded before the setup's own setup.sql, which replaces the views it needs.
-- docs/SETUP.md explains every column. A view of the setup may have any part of the columns: plan.sql fills in the rest.

-- Fills the holes of a template with one row. Every statement and page of the runner is made this way.
CREATE OR REPLACE MACRO render(template, one_row) AS
    tera_render(template, one_row::JSON, autoescape := false, template_path := concat(getenv('RUNNER_HOME'), '/templates/*.tera'));

-- Where the runner keeps a server's files: its pid file is <path>.pid and its output <path>.log. A setup may put more beside them.
CREATE OR REPLACE MACRO server_file(backend, server) AS replace(replace(concat(backend, '-', server), ',', ''), ' ', '-');
CREATE OR REPLACE MACRO state_path(backend, server) AS concat(getenv('RESULTS_DIR'), '/', server_file(backend, server));

CREATE OR REPLACE VIEW project AS SELECT 'Server comparison' AS title;
CREATE OR REPLACE VIEW project_backends AS SELECT NULL::VARCHAR AS backend WHERE false;
CREATE OR REPLACE VIEW project_fixes AS SELECT NULL::VARCHAR AS run_id WHERE false;
CREATE OR REPLACE VIEW project_layers AS SELECT NULL::VARCHAR AS layer, NULL::VARCHAR AS frame WHERE false;
CREATE OR REPLACE VIEW project_layer_groups AS SELECT 1 AS place, 'All of it' AS title, 'rest' AS css, ['other'] AS layers;
