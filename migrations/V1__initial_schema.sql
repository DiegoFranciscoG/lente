-- LENTE project database, schema version 1.
--
-- The migration runner applies this file inside a transaction on a connection
-- that has already executed `PRAGMA foreign_keys = ON`.
-- Timestamps are UTC text in the form YYYY-MM-DDTHH:MM:SSZ.

-- ---------------------------------------------------------------------------
-- Catalogs: closed vocabularies kept as data, not as literals in the code
-- ---------------------------------------------------------------------------

CREATE TABLE origin_kind (
    code        TEXT PRIMARY KEY,
    description TEXT NOT NULL
) STRICT, WITHOUT ROWID;

INSERT INTO origin_kind (code, description) VALUES
    ('own',           'Binary or file built or owned by the analyst'),
    ('free_software', 'Software distributed under a free or open source licence'),
    ('public_format', 'File in a publicly documented format'),
    ('authorized',    'Material analysed with explicit permission from its owner');

CREATE TABLE protection_state (
    code            TEXT PRIMARY KEY,
    description     TEXT NOT NULL,
    blocks_analysis INTEGER NOT NULL CHECK (blocks_analysis IN (0, 1))
) STRICT, WITHOUT ROWID;

INSERT INTO protection_state (code, description, blocks_analysis) VALUES
    ('none',      'No protection declared or detected',                     0),
    ('encrypted', 'Content is encrypted',                                   1),
    ('protected', 'A technological protection measure applies to the file', 1);

CREATE TABLE finding_kind (
    code        TEXT PRIMARY KEY,
    description TEXT NOT NULL
) STRICT, WITHOUT ROWID;

INSERT INTO finding_kind (code, description) VALUES
    ('string',          'Printable string'),
    ('url',             'URL or host name stored as text'),
    ('embedded_format', 'Signature of another format inside the file'),
    ('high_entropy',    'Region whose entropy exceeds the configured threshold');

CREATE TABLE finding_severity (
    code        TEXT PRIMARY KEY,
    description TEXT NOT NULL,
    rank        INTEGER NOT NULL UNIQUE
) STRICT, WITHOUT ROWID;

INSERT INTO finding_severity (code, description, rank) VALUES
    ('info',   'Informational',       0),
    ('review', 'Worth a manual look', 1);

CREATE TABLE run_status (
    code        TEXT PRIMARY KEY,
    description TEXT NOT NULL
) STRICT, WITHOUT ROWID;

INSERT INTO run_status (code, description) VALUES
    ('ok',      'The map parsed the target completely'),
    ('partial', 'The map stopped early; fields before the error are valid'),
    ('error',   'The map failed before producing any field');

-- ---------------------------------------------------------------------------
-- Entities
-- ---------------------------------------------------------------------------

-- A file under analysis. It is referenced by path and hash, never copied.
CREATE TABLE target (
    id               INTEGER PRIMARY KEY,
    path             TEXT    NOT NULL CHECK (length(path) > 0),
    sha256           TEXT    NOT NULL UNIQUE
                             CHECK (length(sha256) = 64 AND sha256 NOT GLOB '*[^0-9a-f]*'),
    size_bytes       INTEGER NOT NULL CHECK (size_bytes >= 0),
    detected_type    TEXT,
    origin           TEXT    NOT NULL REFERENCES origin_kind (code),
    protection       TEXT    NOT NULL DEFAULT 'none' REFERENCES protection_state (code),
    first_seen_at    TEXT    NOT NULL
                             CHECK (first_seen_at IS strftime('%Y-%m-%dT%H:%M:%SZ', first_seen_at)),
    last_analyzed_at TEXT    CHECK (last_analyzed_at IS NULL
                                    OR last_analyzed_at IS strftime('%Y-%m-%dT%H:%M:%SZ', last_analyzed_at))
) STRICT;

-- A note the analyst attaches to a byte range.
CREATE TABLE annotation (
    id          INTEGER PRIMARY KEY,
    target_id   INTEGER NOT NULL REFERENCES target (id) ON DELETE CASCADE,
    byte_offset INTEGER NOT NULL CHECK (byte_offset >= 0),
    byte_length INTEGER NOT NULL CHECK (byte_length >= 1),
    label       TEXT    NOT NULL CHECK (length(label) BETWEEN 1 AND 64),
    comment     TEXT    NOT NULL DEFAULT '',
    author      TEXT    NOT NULL DEFAULT '' CHECK (length(author) <= 32),
    created_at  TEXT    NOT NULL
                        CHECK (created_at IS strftime('%Y-%m-%dT%H:%M:%SZ', created_at)),
    updated_at  TEXT    NOT NULL
                        CHECK (updated_at IS strftime('%Y-%m-%dT%H:%M:%SZ', updated_at)),
    CHECK (updated_at >= created_at)
) STRICT;

CREATE INDEX annotation_by_position ON annotation (target_id, byte_offset);

-- Something the static analysis noticed by itself.
CREATE TABLE finding (
    id          INTEGER PRIMARY KEY,
    target_id   INTEGER NOT NULL REFERENCES target (id) ON DELETE CASCADE,
    kind        TEXT    NOT NULL REFERENCES finding_kind (code),
    severity    TEXT    NOT NULL DEFAULT 'info' REFERENCES finding_severity (code),
    byte_offset INTEGER NOT NULL CHECK (byte_offset >= 0),
    byte_length INTEGER NOT NULL CHECK (byte_length >= 1),
    detail      TEXT    NOT NULL,
    found_at    TEXT    NOT NULL
                        CHECK (found_at IS strftime('%Y-%m-%dT%H:%M:%SZ', found_at))
) STRICT;

CREATE INDEX finding_by_position ON finding (target_id, byte_offset);

-- One execution of a map against a target. The map hash and the engine
-- version make the result reproducible.
CREATE TABLE map_run (
    id             INTEGER PRIMARY KEY,
    target_id      INTEGER NOT NULL REFERENCES target (id) ON DELETE CASCADE,
    map_name       TEXT    NOT NULL CHECK (length(map_name) > 0),
    map_version    TEXT    NOT NULL,
    map_sha256     TEXT    NOT NULL
                           CHECK (length(map_sha256) = 64 AND map_sha256 NOT GLOB '*[^0-9a-f]*'),
    engine_version TEXT    NOT NULL,
    status         TEXT    NOT NULL REFERENCES run_status (code),
    error_offset   INTEGER CHECK (error_offset IS NULL OR error_offset >= 0),
    error_message  TEXT,
    ran_at         TEXT    NOT NULL
                           CHECK (ran_at IS strftime('%Y-%m-%dT%H:%M:%SZ', ran_at)),
    CHECK (
        (status = 'ok' AND error_offset IS NULL AND error_message IS NULL)
        OR (status <> 'ok' AND error_message IS NOT NULL)
    )
) STRICT;

CREATE INDEX map_run_by_target ON map_run (target_id, ran_at);

-- ---------------------------------------------------------------------------
-- Rules that span two tables
-- ---------------------------------------------------------------------------

-- A changed file has another hash, so it is another target.
CREATE TRIGGER target_identity_is_immutable
BEFORE UPDATE OF sha256, size_bytes ON target
WHEN NEW.sha256 IS NOT OLD.sha256 OR NEW.size_bytes IS NOT OLD.size_bytes
BEGIN
    SELECT RAISE(ABORT, 'a target is immutable: a changed file is a new target');
END;

-- A target whose protection blocks analysis never gets a map run.
CREATE TRIGGER map_run_respects_protection
BEFORE INSERT ON map_run
WHEN (SELECT p.blocks_analysis
        FROM target t JOIN protection_state p ON p.code = t.protection
       WHERE t.id = NEW.target_id) = 1
BEGIN
    SELECT RAISE(ABORT, 'the target is protected: analysis stops here');
END;

CREATE TRIGGER annotation_inside_target_insert
BEFORE INSERT ON annotation
WHEN NEW.byte_offset + NEW.byte_length > (SELECT size_bytes FROM target WHERE id = NEW.target_id)
BEGIN
    SELECT RAISE(ABORT, 'annotation range exceeds the target size');
END;

CREATE TRIGGER annotation_inside_target_update
BEFORE UPDATE OF target_id, byte_offset, byte_length ON annotation
WHEN NEW.byte_offset + NEW.byte_length > (SELECT size_bytes FROM target WHERE id = NEW.target_id)
BEGIN
    SELECT RAISE(ABORT, 'annotation range exceeds the target size');
END;

CREATE TRIGGER finding_inside_target_insert
BEFORE INSERT ON finding
WHEN NEW.byte_offset + NEW.byte_length > (SELECT size_bytes FROM target WHERE id = NEW.target_id)
BEGIN
    SELECT RAISE(ABORT, 'finding range exceeds the target size');
END;

CREATE TRIGGER finding_inside_target_update
BEFORE UPDATE OF target_id, byte_offset, byte_length ON finding
WHEN NEW.byte_offset + NEW.byte_length > (SELECT size_bytes FROM target WHERE id = NEW.target_id)
BEGIN
    SELECT RAISE(ABORT, 'finding range exceeds the target size');
END;

PRAGMA user_version = 1;
