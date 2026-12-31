-- The smallest useful setup: two servers and three tests. docs/SETUP.md lists every column a setup may use.
CREATE OR REPLACE VIEW project AS
SELECT 'Does a cache help?' AS title, 'python3 --version' AS versions_command;

CREATE OR REPLACE VIEW project_servers AS
SELECT UNNEST([
    {server: 'cache', title: 'With a cache', port: 18601, against: 'plain', start_command: 'python3 server.py cache 18601'},
    {server: 'plain', title: 'Without', port: 18602, against: 'plain', start_command: 'python3 server.py plain 18602'}
], recursive := true);

CREATE OR REPLACE VIEW project_tests AS
SELECT UNNEST([
    {test: 'primes', target: '/primes/[1-9][0-9]{0,2}', sample: '/primes/100', connections: [1, 8], kind: 'speed', expected: '200'},
    {test: 'unknown path', target: '/nope', sample: '/nope', connections: [8], kind: 'speed', expected: '404'},
    {test: 'not a number', target: NULL, sample: '/primes/x', connections: NULL, kind: 'answer', expected: '404'}
], recursive := true);
