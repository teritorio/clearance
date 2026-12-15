DROP SCHEMA IF EXISTS test CASCADE;
\set schema test
\i lib/time_machine/sql/schema/schema.sql
\i lib/time_machine/sql/schema/schema_geom.sql
\i lib/time_machine/sql/schema/schema_changes_geom.sql
\i lib/time_machine/sql/schema/schema-check-integrity.sql

\set proj 4326
\set default_distance 100
\set distance 100
\set group_id_polys '\'[["pop", { "type": "Polygon", "coordinates": [ [ [ -180 , -90 ], [ -180, 90 ], [ 180, 90 ], [ 180, -90 ], [ -180 , -90 ] ] ] }]]\''

\i lib/time_machine/sql/31_fetch_changes.sql

CREATE TEMP VIEW a AS
SELECT * FROM fetch_locha_changes(:group_id_polys::jsonb);

-- No changes
BEGIN;
INSERT INTO osm_base_n (id, version, changeset_id, created, uid, tags, lon, lat) VALUES
  (1, 1, 1, NULL, NULL, NULL, 1, 1),
  (101, 1, 1, NULL, NULL, NULL, 1, 1),
  (102, 1, 1, NULL, NULL, NULL, 1, 1)
;
INSERT INTO osm_base_w (id, version, changeset_id, created, uid, tags, nodes) VALUES
  (100, 1, 1, NULL, NULL, NULL, ARRAY[101])
;
COMMIT;

\i lib/time_machine/sql/30_set_locha_id.sql

do $$ BEGIN
  ASSERT 0 = (SELECT count(*) FROM a),
    (SELECT * FROM a);
END; $$ LANGUAGE plpgsql;


-- Change node location
BEGIN;
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled, locha_id, cc_id) VALUES
  ('n', 1, 3, true, 4, NULL, NULL, NULL, 3, 3, NULL, NULL, true, NULL, 1)
;
COMMIT;

\i lib/time_machine/sql/30_set_locha_id.sql

do $$ BEGIN
  ASSERT 1 = (SELECT count(*) FROM a),
    'Changes numbers';
  ASSERT 2 = (SELECT jsonb_array_length(p) FROM a),
    'Objects version';

  -- base
  ASSERT '1' = (SELECT p->0->>'version' FROM a),
    'Version base';
  ASSERT 'false' = (SELECT p->0->>'deleted' FROM a),
    'Deleted base';

  -- change
  ASSERT '3' = (SELECT p->1->>'version' FROM a),
    'Version change';
  ASSERT 'true' = (SELECT p->1->>'deleted' FROM a),
    'Deleted change';
END; $$ LANGUAGE plpgsql;


-- Get the changeset
BEGIN;
INSERT INTO osm_changesets VALUES
  (1, '1999-01-08 04:05:06', NULL, false, 'bob', 1, NULL, NULL, NULL, NULL, 0, 0, '{}'::jsonb),
  (2, '1999-01-08 04:05:06', NULL, false, 'bob', 1, NULL, NULL, NULL, NULL, 0, 0, '{}'::jsonb),
  (3, '1999-01-08 04:05:06', NULL, false, 'bob', 1, NULL, NULL, NULL, NULL, 0, 0, '{}'::jsonb),
  (4, '1999-01-08 04:05:06', NULL, false, 'bob', 1, NULL, NULL, NULL, NULL, 0, 0, '{}'::jsonb)
;
COMMIT;

\i lib/time_machine/sql/30_set_locha_id.sql

do $$ BEGIN
  ASSERT (SELECT p->1->>'changeset' FROM a) IS NOT NULL,
    (SELECT p->1->>'changeset' FROM a);
END; $$ LANGUAGE plpgsql;


-- Change way nodes
BEGIN;
TRUNCATE osm_changes CASCADE;
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled, locha_id, cc_id) VALUES
  ('w', 100, 2, false, 2, NULL, NULL, NULL, 1, 1, ARRAY[101, 102], NULL, true, NULL, 100)
;
COMMIT;

\i lib/time_machine/sql/30_set_locha_id.sql

do $$ BEGIN
  ASSERT 1 = (SELECT count(*) FROM a),
    'Changes numbers';

  -- base
  ASSERT '1' = (SELECT p->0->>'version' FROM a),
    'Version base';
  ASSERT 'false' = (SELECT p->0->>'deleted' FROM a),
    'Deleted base';

  -- change
  ASSERT '2' = (SELECT p->1->>'version' FROM a),
    'Version change';
  ASSERT 'false' = (SELECT p->1->>'deleted' FROM a),
    'Deleted change';
END; $$ LANGUAGE plpgsql;
