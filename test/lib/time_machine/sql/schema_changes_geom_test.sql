DROP SCHEMA IF EXISTS test CASCADE;
\set schema test
\i lib/time_machine/sql/schema/schema.sql
\i lib/time_machine/sql/schema/schema_geom.sql
\i lib/time_machine/sql/schema/schema_changes_geom.sql
\i lib/time_machine/sql/schema/schema-check-integrity.sql

-- Test osm_base_w update

BEGIN;
INSERT INTO osm_base_n (id, version, changeset_id, created, uid, tags, lon, lat) VALUES
  (1, 1, 1, NULL, NULL, NULL, 1, 1),
  (2, 1, 1, NULL, NULL, NULL, 2, 2)
;
INSERT INTO osm_base_w (id, version, changeset_id, created, uid, tags, nodes) VALUES
  (3, 1, 1, NULL, NULL, NULL, ARRAY[1, 2])
;
COMMIT;


-- Test change node location
BEGIN;
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled) VALUES
  ('n', 1, 2, false, 1, NULL, NULL, NULL, 3, 3, NULL, NULL, true)
;
COMMIT;
SELECT osm_changes_rec_update();

do $$ BEGIN
  ASSERT 'POINT(3 3)' = (SELECT ST_AsText(geom) FROM osm_changes_geom WHERE objtype = 'n' AND id = 1),
    (SELECT ST_AsText(geom) FROM osm_changes_geom WHERE objtype = 'n' AND id = 1);
  ASSERT 1 = (SELECT count(*) FROM osm_changes_rec_w_ids WHERE osm_changes_n_id = 1 AND osm_base_w_id = 3),
    (SELECT count(*) FROM osm_changes_rec_w_ids WHERE osm_changes_n_id = 1 AND osm_base_w_id = 3);
  ASSERT 1 = (SELECT count(*) FROM osm_changes_rec WHERE objtype = 'w' AND id = 3 AND synthetic_from_base = true),
    (SELECT count(*) FROM osm_changes_rec WHERE objtype = 'w' AND id = 3 AND synthetic_from_base = true);
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;

-- Test change way nodes
BEGIN;
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled) VALUES
  ('w', 3, 2, false, 1, NULL, NULL, NULL, NULL, NULL, ARRAY[1, 1], NULL, true)
;
COMMIT;
SELECT osm_changes_rec_update();

do $$ BEGIN
  ASSERT 'POINT(1 1)' = (SELECT ST_AsText(geom) FROM osm_changes_geom WHERE objtype = 'w'),
    (SELECT ST_AsText(geom) FROM osm_changes_geom WHERE objtype = 'w');
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;

-- Test delete way
BEGIN;
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled) VALUES
  ('w', 3, 2, true, 1, NULL, NULL, NULL, NULL, NULL, ARRAY[1, 1], NULL, true)
;
COMMIT;
SELECT osm_changes_rec_update();

do $$ BEGIN
  ASSERT true = (SELECT deleted FROM osm_changes_geom WHERE objtype = 'w'),
    (SELECT deleted FROM osm_changes_geom WHERE objtype = 'w');
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;

-- Test unchanged node location does not create rec ids
BEGIN;
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled) VALUES
  ('n', 2, 2, false, 1, NULL, NULL, NULL, 2, 2, NULL, NULL, true)
;
COMMIT;
SELECT osm_changes_rec_update();

do $$ BEGIN
  ASSERT 0 = (SELECT count(*) FROM osm_changes_rec_w_ids WHERE osm_changes_n_id = 2),
    (SELECT count(*) FROM osm_changes_rec_w_ids WHERE osm_changes_n_id = 2);
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;

-- Test node to relation direct member
BEGIN;
INSERT INTO osm_base_r (id, version, changeset_id, created, uid, tags, members) VALUES
  (4, 1, 1, NULL, NULL, NULL, '[{"type":"n","ref":1,"role":""}]'::jsonb)
;
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled) VALUES
  ('n', 1, 3, false, 1, NULL, NULL, NULL, 4, 4, NULL, NULL, true)
;
COMMIT;
SELECT osm_changes_rec_update();

do $$ BEGIN
  ASSERT 1 = (SELECT count(*) FROM osm_changes_rec_r_ids WHERE osm_changes_n_id = 1 AND osm_base_r_id = 4),
    (SELECT count(*) FROM osm_changes_rec_r_ids WHERE osm_changes_n_id = 1 AND osm_base_r_id = 4);
  ASSERT 1 = (SELECT count(*) FROM osm_changes_rec WHERE objtype = 'r' AND id = 4 AND synthetic_from_base = true),
    (SELECT count(*) FROM osm_changes_rec WHERE objtype = 'r' AND id = 4 AND synthetic_from_base = true);
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;

-- Test node to relation via way
BEGIN;
INSERT INTO osm_base_r (id, version, changeset_id, created, uid, tags, members) VALUES
  (5, 1, 1, NULL, NULL, NULL, '[{"type":"w","ref":3,"role":""}]'::jsonb)
;
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled) VALUES
  ('n', 1, 4, false, 1, NULL, NULL, NULL, 5, 5, NULL, NULL, true)
;
COMMIT;
SELECT osm_changes_rec_update();

do $$ BEGIN
  ASSERT 1 = (SELECT count(*) FROM osm_changes_rec_r_ids WHERE osm_changes_n_id = 1 AND osm_base_r_id = 5),
    (SELECT count(*) FROM osm_changes_rec_r_ids WHERE osm_changes_n_id = 1 AND osm_base_r_id = 5);
  ASSERT 1 = (SELECT count(*) FROM osm_changes_rec WHERE objtype = 'r' AND id = 5 AND synthetic_from_base = true),
    (SELECT count(*) FROM osm_changes_rec WHERE objtype = 'r' AND id = 5 AND synthetic_from_base = true);
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;

-- Test idempotency
BEGIN;
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled) VALUES
  ('n', 1, 5, false, 1, NULL, NULL, NULL, 6, 6, NULL, NULL, true)
;
COMMIT;
SELECT osm_changes_rec_update();

do $$ BEGIN
  ASSERT 1 = (SELECT count(*) FROM osm_changes_rec_w_ids WHERE osm_changes_n_id = 1 AND osm_base_w_id = 3),
    (SELECT count(*) FROM osm_changes_rec_w_ids WHERE osm_changes_n_id = 1 AND osm_base_w_id = 3);
END; $$ LANGUAGE plpgsql;

SELECT osm_changes_rec_update();

do $$ BEGIN
  ASSERT 1 = (SELECT count(*) FROM osm_changes_rec_w_ids WHERE osm_changes_n_id = 1 AND osm_base_w_id = 3),
    (SELECT count(*) FROM osm_changes_rec_w_ids WHERE osm_changes_n_id = 1 AND osm_base_w_id = 3);
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;

-- Test two moved nodes in same way
BEGIN;
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled) VALUES
  ('n', 1, 6, false, 1, NULL, NULL, NULL, 7, 7, NULL, NULL, true),
  ('n', 2, 2, false, 1, NULL, NULL, NULL, 8, 8, NULL, NULL, true)
;
COMMIT;
SELECT osm_changes_rec_update();

do $$ BEGIN
  ASSERT 2 = (SELECT count(*) FROM osm_changes_rec_w_ids WHERE osm_base_w_id = 3 AND osm_changes_n_id IN (1, 2)),
    (SELECT count(*) FROM osm_changes_rec_w_ids WHERE osm_base_w_id = 3 AND osm_changes_n_id IN (1, 2));
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;

-- Test deleted node change ignored
BEGIN;
INSERT INTO osm_changes (objtype, id, version, deleted, changeset_id, created, uid, tags, lon, lat, nodes, members, cibled) VALUES
  ('n', 1, 7, true, 1, NULL, NULL, NULL, 9, 9, NULL, NULL, true)
;
COMMIT;
SELECT osm_changes_rec_update();

do $$ BEGIN
  ASSERT 0 = (SELECT count(*) FROM osm_changes_rec_w_ids WHERE osm_changes_n_id = 1),
    (SELECT count(*) FROM osm_changes_rec_w_ids WHERE osm_changes_n_id = 1);
END; $$ LANGUAGE plpgsql;
TRUNCATE osm_changes CASCADE;
