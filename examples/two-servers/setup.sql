-- The smallest useful setup: two servers and three tests. docs/SETUP.md lists every column a setup may use.
CREATE OR REPLACE VIEW project AS
SELECT 'One thread or many?' AS title, 'python3 --version' AS versions_command;

CREATE OR REPLACE VIEW project_servers AS
SELECT UNNEST([
    {server: 'threads', title: 'Threaded server', port: 18601, against: 'one', start_command: 'python3 server.py threads 18601'},
    {server: 'one', title: 'Single-threaded server', port: 18602, against: 'one', start_command: 'python3 server.py one 18602'}
], recursive := true);

CREATE OR REPLACE VIEW project_tests AS
SELECT UNNEST([
    {test: 'square', target: '/square/[1-9][0-9]{0,3}', sample: '/square/12', connections: [1, 8], kind: 'speed', expected: '200'},
    {test: 'unknown path', target: '/nope', sample: '/nope', connections: [8], kind: 'speed', expected: '404'},
    {test: 'not a number', target: NULL, sample: '/square/x', connections: NULL, kind: 'answer', expected: '404'}
], recursive := true);
