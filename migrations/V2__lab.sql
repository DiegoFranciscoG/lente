-- LENTE project database, schema version 2: the practice lab.
--
-- One row per challenge solved. The first correct answer is the one that
-- counts: answering again does not change the score.

CREATE TABLE lab_result (
    challenge_id TEXT    PRIMARY KEY
                         CHECK (length(challenge_id) BETWEEN 1 AND 64
                                AND challenge_id NOT GLOB '*[^a-z0-9_-]*'),
    points       INTEGER NOT NULL CHECK (points BETWEEN 1 AND 1000),
    solved_at    TEXT    NOT NULL
                         CHECK (solved_at IS strftime('%Y-%m-%dT%H:%M:%SZ', solved_at))
) STRICT, WITHOUT ROWID;

PRAGMA user_version = 2;
