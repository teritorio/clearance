DROP SCHEMA IF EXISTS test CASCADE;
\set schema test
\i lib/time_machine/sql/schema/schema.sql
\i lib/time_machine/sql/schema/schema_geom.sql
\i lib/time_machine/sql/schema/schema_changes_geom.sql
\i lib/time_machine/sql/schema/schema-check-integrity.sql

\set polygon NULL
\set osm_filter_tags false
\set osm_diff_tags true
\set locha_cluster_distance 0
\set proj 4326
\set distance_default 1
\set distance 'CASE WHEN _.tags is NOT NULL THEN 1 ELSE 1 END'


-- No changes
BEGIN;
INSERT INTO osm_base_n_lat_lon (id, version, changeset_id, created, uid, tags, lon, lat) VALUES
  (1, 1, 1, NULL, NULL, NULL, 1, 1)
;
COMMIT;

SELECT osm_changes_rec_update();
\i lib/time_machine/sql/20_changes_uncibled.sql

do $$ BEGIN
  ASSERT 0 = (SELECT count(*) FROM changes_update),
    (SELECT count(*) FROM changes_update);
END; $$ LANGUAGE plpgsql;


-- Change node location
BEGIN;
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled, locha_id, cc_id) VALUES
  ('n', 1, 2, false, 1, NULL, NULL, NULL, 3, 3, NULL, NULL, true, NULL, 1)
;
COMMIT;

SELECT osm_changes_rec_update();
\i lib/time_machine/sql/20_changes_uncibled.sql

do $$ BEGIN
  ASSERT 1 = (SELECT count(*) FROM changes_update),
    (SELECT count(*) FROM changes_update);
END; $$ LANGUAGE plpgsql;


-- Test include or exclude
BEGIN;
TRUNCATE osm_base_n_lat_lon;
TRUNCATE osm_changes CASCADE;

INSERT INTO osm_base_n_lat_lon (id, version, changeset_id, created, uid, tags, lon, lat) VALUES
  (1, 1, 1, NULL, NULL, '{"a": "a"}'::jsonb, 1, 1)
;

INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled, locha_id, cc_id) VALUES
  ('n', 1, 2, false, 1, NULL, NULL, '{"b": "b"}'::jsonb, 1, 1, NULL, NULL, true, NULL, 1)
;
COMMIT;

-- Base in tags, but changes not
\set osm_filter_tags '_.tags?\'a\''
\set osm_diff_tags '(((base.tags?\'a\') OR (changes.tags?\'a\')) AND (base.tags->>\'a\' IS DISTINCT FROM changes.tags->>\'a\'))'
SELECT osm_changes_rec_update();
\i lib/time_machine/sql/20_changes_uncibled.sql

do $$ BEGIN
  ASSERT 0 = (SELECT count(*) FROM changes_update),
    (SELECT count(*) FROM changes_update);
END; $$ LANGUAGE plpgsql;

-- Base not in tags, but change yes
\set osm_filter_tags '_.tags?\'b\''
\set osm_diff_tags '(((base.tags?\'b\') OR (changes.tags?\'b\')) AND (base.tags->>\'b\' IS DISTINCT FROM changes.tags->>\'b\'))'
SELECT osm_changes_rec_update();
\i lib/time_machine/sql/20_changes_uncibled.sql

do $$ BEGIN
  ASSERT 0 = (SELECT count(*) FROM changes_update),
    (SELECT count(*) FROM changes_update);
END; $$ LANGUAGE plpgsql;
\set osm_diff_tags true

-- All not in tags
\set osm_filter_tags '_.tags?\'z\''
SELECT osm_changes_rec_update();
\i lib/time_machine/sql/20_changes_uncibled.sql

do $$ BEGIN
  ASSERT 1 = (SELECT count(*) FROM changes_update),
    (SELECT count(*) FROM changes_update);
END; $$ LANGUAGE plpgsql;

-- All in tags
\set osm_filter_tags '_.tags?\'a\' OR _.tags?\'b\''
SELECT osm_changes_rec_update();
\i lib/time_machine/sql/20_changes_uncibled.sql

do $$ BEGIN
  ASSERT 0 = (SELECT count(*) FROM changes_update),
    (SELECT count(*) FROM changes_update);
END; $$ LANGUAGE plpgsql;


-- Test transitive changes


TRUNCATE osm_base_n_lat_lon;
TRUNCATE osm_changes CASCADE;
INSERT INTO osm_base_n_lat_lon (id, version, changeset_id, created, uid, tags, lon, lat) VALUES
  (1, 1, 1, NULL, NULL, '{"a": "a"}'::jsonb, 1, 1),
  (2, 1, 1, NULL, NULL, '{"b": "b"}'::jsonb, 2, 2),
  (9, 1, 1, NULL, NULL, '{"z": "z"}'::jsonb, 9, 9)
;
INSERT INTO osm_base_w (id, version, changeset_id, created, uid, tags, nodes) VALUES
  (100, 1, 1, NULL, NULL, '{"w": "w"}'::jsonb, ARRAY[1, 2])
;
INSERT INTO osm_base_r (id, version, changeset_id, created, uid, tags, members) VALUES
  (1000, 1, 1, NULL, NULL, '{"r": "r"}'::jsonb, '[{"type":"n","ref":9,"role":""}]'::jsonb),
  (1001, 1, 1, NULL, NULL, '{"r": "r"}'::jsonb, '[{"type":"w","ref":100,"role":""}]'::jsonb)
;


-- Test non propagation
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled) VALUES
  -- cibled
  ('n', 1, 2, false, 1, NULL, NULL, '{"a": "a"}'::jsonb, 3, 3, NULL, NULL, true),
  -- not cibled
  ('n', 9, 2, false, 1, NULL, NULL, NULL, 9, 9, NULL, NULL, false)
;
\set osm_filter_tags '_.tags?\'a\''
SELECT osm_changes_rec_update();
\i lib/time_machine/sql/20_changes_uncibled.sql

do $$ BEGIN
  ASSERT array[9]::bigint[] = (SELECT array_agg(id) FROM changes_update),
    (SELECT array_agg(id) FROM changes_update);
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;


-- From ways change, we should get the nodes change
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled, locha_id, cc_id) VALUES
  -- cibled
  ('w', 100, 2, false, 2, NULL, NULL, '{"a": "a"}'::jsonb, 1, 1, ARRAY[1, 2], NULL, true, NULL, 2),
  -- included by transity
  ('n', 1, 2, false, 1, NULL, NULL, NULL, 3, 3, NULL, NULL, false, NULL, 1),
  -- not cibled
  ('n', 9, 2, false, 1, NULL, NULL, NULL, 9, 9, NULL, NULL, true, NULL, 3)
;
\set osm_filter_tags '_.tags?\'a\''
SELECT osm_changes_rec_update();
\i lib/time_machine/sql/20_changes_uncibled.sql

do $$ BEGIN
  ASSERT array[9]::bigint[] = (SELECT array_agg(id) FROM changes_update),
    (SELECT array_agg(id) FROM changes_update);
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;


-- Remove node from way, and delete node
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled, locha_id, cc_id) VALUES
  -- cibled
  ('w', 100, 2, false, 2, NULL, NULL, '{"w": "w"}'::jsonb, 1, 1, ARRAY[1, 9], NULL, true, NULL, 100),
  -- not cibled
  ('n', 2, 1, true, 1, NULL, NULL, NULL, 2, 2, NULL, NULL, false, NULL, 2)
;
\set osm_filter_tags '_.tags?\'w\''
SELECT osm_changes_rec_update();
\i lib/time_machine/sql/20_changes_uncibled.sql

do $$ BEGIN
  ASSERT (SELECT array_agg(id) FROM changes_update) IS NULL;
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;


-- Tow cibled cibled ways, connection by one node, should have the same cc_id
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled, locha_id, cc_id) VALUES
  -- cibled
  ('w', 100, 2, false, 2, NULL, NULL, '{"w": "w"}'::jsonb, NULL, NULL, ARRAY[1, 2], NULL, true, NULL, NULL),
  ('w', 101, 2, false, 2, NULL, NULL, '{"w": "w"}'::jsonb, NULL, NULL, ARRAY[2, 3], NULL, true, NULL, NULL),
  -- not cibled
  ('n', 1, 1, false, 1, NULL, NULL, NULL, 1, 1, NULL, NULL, false, NULL, NULL),
  ('n', 2, 1, false, 1, NULL, NULL, NULL, 2, 2, NULL, NULL, false, NULL, NULL),
  ('n', 3, 1, false, 1, NULL, NULL, NULL, 3, 3, NULL, NULL, false, NULL, NULL)
;
\set osm_filter_tags '_.tags?\'w\''
SELECT osm_changes_rec_update();
\i lib/time_machine/sql/20_changes_uncibled.sql

do $$ BEGIN
  ASSERT array[1, 1]::bigint[] = (SELECT array_agg(cc_id) FROM osm_changes WHERE objtype = 'w' GROUP BY cc_id),
    (SELECT array_agg(DISTINCT cc_id) FROM osm_changes WHERE objtype = 'w' GROUP BY cc_id);
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;


-- Tow cibled ways, connection by one node not in changes, should have the same cc_id
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled, locha_id, cc_id) VALUES
  -- cibled
  ('w', 100, 2, false, 2, NULL, NULL, '{"w": "w"}'::jsonb, NULL, NULL, ARRAY[1], NULL, true, NULL, NULL),
  ('w', 101, 2, false, 2, NULL, NULL, '{"w": "w"}'::jsonb, NULL, NULL, ARRAY[1], NULL, true, NULL, NULL)
;
\set osm_filter_tags '_.tags?\'w\''
SELECT osm_changes_rec_update();
\i lib/time_machine/sql/20_changes_uncibled.sql

do $$ BEGIN
  ASSERT array[1, 1]::bigint[] = (SELECT array_agg(cc_id) FROM osm_changes WHERE objtype = 'w' GROUP BY cc_id),
    (SELECT array_agg(DISTINCT cc_id) FROM osm_changes WHERE objtype = 'w' GROUP BY cc_id);
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;


-- Untagged node move affecting a way must not be auto-applied
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled, locha_id, cc_id) VALUES
  ('n', 1, 2, false, 2, NULL, NULL, NULL, 10, 10, NULL, NULL, false, NULL, NULL)
;

\set osm_filter_tags '_.tags?\'w\''
\set osm_diff_tags true
SELECT osm_changes_rec_update();
\i lib/time_machine/sql/20_changes_uncibled.sql

do $$ BEGIN
  ASSERT 0 = (SELECT count(*) FROM changes_update),
    (SELECT count(*) FROM changes_update);
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;


-- Untagged node move affecting a relation must not be auto-applied
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled, locha_id, cc_id) VALUES
  ('n', 9, 2, false, 2, NULL, NULL, NULL, 0, 0, NULL, NULL, false, NULL, NULL)
;

\set osm_filter_tags '_.tags?\'r\''
\set osm_diff_tags true
SELECT osm_changes_rec_update();
\i lib/time_machine/sql/20_changes_uncibled.sql

do $$ BEGIN
  ASSERT 0 = (SELECT count(*) FROM changes_update),
    (SELECT count(*) FROM changes_update);
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;


-- Untagged node move affecting a relation via a way must not be auto-applied
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled, locha_id, cc_id) VALUES
  ('n', 1, 2, false, 2, NULL, NULL, NULL, 10, 10, NULL, NULL, false, NULL, NULL)
;

\set osm_filter_tags '_.tags?\'r\''
\set osm_diff_tags true
SELECT osm_changes_rec_update();
\i lib/time_machine/sql/20_changes_uncibled.sql

do $$ BEGIN
  ASSERT 0 = (SELECT count(*) FROM changes_update),
    (SELECT count(*) FROM changes_update);
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;
