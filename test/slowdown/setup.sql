-- Tests --max-slower on servers whose difference is known: one that equals `today`, and ones made slower by 5, 10 and 20%.
--   bench-runner run test/slowdown --max-slower 3 --servers "server IN ('today', 'same')"          has to pass
--   bench-runner run test/slowdown --max-slower 3 --servers "server IN ('today', '20 slower')"     has to end with exit code 3
CREATE OR REPLACE VIEW project AS
SELECT 'Is a slowdown noticed?' AS title, 'python3 --version' AS versions_command;

CREATE OR REPLACE VIEW project_servers AS
SELECT server, 18620 + place AS port, 'today' AS against, format('python3 server.py {} {}', slower, port) AS start_command
FROM (SELECT UNNEST([{server: 'today', place: 1, slower: 0}, {server: 'same', place: 2, slower: 0}, {server: '5 slower', place: 3, slower: 5},
                     {server: '10 slower', place: 4, slower: 10}, {server: '20 slower', place: 5, slower: 20}], recursive := true));

CREATE OR REPLACE VIEW project_tests AS
SELECT 'work' AS test, '/' AS target, [1, 4] AS connections;
