SET search_path TO :"schema", public;

DROP TABLE IF EXISTS osm_changes_rec_w_ids CASCADE;
CREATE TABLE osm_changes_rec_w_ids(
  osm_changes_n_id bigint NOT NULL,
  osm_changes_n_objtype char(1) GENERATED ALWAYS AS ('n') STORED NOT NULL,
  osm_base_w_id bigint NOT NULL REFERENCES osm_base_w(id) ON DELETE CASCADE,
  PRIMARY KEY (osm_changes_n_id, osm_base_w_id),
  FOREIGN KEY (osm_changes_n_id, osm_changes_n_objtype) REFERENCES osm_changes(id, objtype) ON DELETE CASCADE
);
DROP TABLE IF EXISTS osm_changes_rec_r_ids CASCADE;
CREATE TABLE osm_changes_rec_r_ids(
  osm_changes_n_id bigint NOT NULL,
  osm_changes_n_objtype char(1) GENERATED ALWAYS AS ('n') STORED NOT NULL,
  osm_base_r_id bigint NOT NULL REFERENCES osm_base_r(id) ON DELETE CASCADE,
  PRIMARY KEY (osm_changes_n_id, osm_base_r_id),
  FOREIGN KEY (osm_changes_n_id, osm_changes_n_objtype) REFERENCES osm_changes(id, objtype) ON DELETE CASCADE
);

DROP TABLE IF EXISTS osm_changes_update_ids;
CREATE TABLE osm_changes_update_ids(
  objtype char(1) GENERATED ALWAYS AS ('n') STORED NOT NULL,
  id BIGINT PRIMARY KEY,
  FOREIGN KEY (id, objtype) REFERENCES osm_changes(id, objtype) ON DELETE CASCADE
);

DROP TABLE IF EXISTS osm_changes_update_flag;
CREATE TABLE osm_changes_update_flag(
  flag BOOLEAN PRIMARY KEY
);

CREATE OR REPLACE FUNCTION osm_changes_update_log() RETURNS trigger AS $$
BEGIN
  WITH inserted AS (
    INSERT INTO osm_changes_update_ids(id)
    SELECT id FROM new_rows WHERE objtype = 'n'
    ON CONFLICT (id) DO NOTHING
    RETURNING 1
  )
  INSERT INTO osm_changes_update_flag
  SELECT true FROM inserted LIMIT 1
  ON CONFLICT (flag)
  -- Rewrite to force trigger execution even if the flag is already set
  DO UPDATE SET flag = true;

  RETURN NULL;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION unnest_bigint_array_intersect(a bigint[], b bigint[])
RETURNS TABLE (id bigint) AS $$
    SELECT unnest(a)
    INTERSECT
    SELECT unnest(b)
$$ LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE;

CREATE OR REPLACE FUNCTION osm_changes_rec_update() RETURNS VOID AS $$
DECLARE
  n bigint;
BEGIN
    DROP TABLE IF EXISTS update_ids;
    CREATE TEMP TABLE update_ids AS
    SELECT
      osm_changes.id
    FROM
      osm_changes_update_ids
      JOIN osm_changes ON
        osm_changes_update_ids.id = osm_changes.id AND
        osm_changes.objtype = 'n' AND
        NOT osm_changes.deleted
      JOIN osm_base_n ON
        osm_base_n.id = osm_changes.id AND
        (
          osm_base_n.lat != osm_changes.lat OR
          osm_base_n.lon != osm_changes.lon
        )
    ;

    DELETE FROM
      osm_changes_rec_w_ids
    USING
      osm_changes_update_ids
    WHERE
      osm_changes_rec_w_ids.osm_changes_n_id = osm_changes_update_ids.id
    ;

    DELETE FROM
      osm_changes_rec_r_ids
    USING
      osm_changes_update_ids
    WHERE
      osm_changes_rec_r_ids.osm_changes_n_id = osm_changes_update_ids.id
    ;

    IF (SELECT count(*) FROM update_ids) = 0 THEN
      DELETE FROM osm_changes_update_ids;
      DELETE FROM osm_changes_update_flag;
      DROP TABLE IF EXISTS update_ids;
      RETURN;
    END IF;

    -- Node -> Ways
    -- Node -> Ways -> Relations

    DROP TABLE IF EXISTS node_groups;
    CREATE TEMP TABLE IF NOT EXISTS node_groups AS
    WITH
    flagged AS (
        SELECT
            id,
            (id - LAG(id, 1, id) OVER (ORDER BY id) > 10000)::int AS is_break
        FROM
            update_ids
    ),
    batch AS (
        SELECT
            id,
            sum(is_break) OVER (ORDER BY id) AS batch_num
        FROM
            flagged
    ),
    numbered AS (
        SELECT
            id,
            batch_num,
            (row_number() OVER (PARTITION BY batch_num ORDER BY id) - 1) / 10000 AS chunk_num
        FROM
            batch
    )
    SELECT
        array_agg(id ORDER BY id) AS ids
    FROM
        numbered
    GROUP BY
        batch_num, chunk_num
    ORDER BY
        batch_num, chunk_num
    ;
    ANALYZE node_groups;

    CREATE TEMP TABLE osm_changes_rec_w_ids_new (
      osm_changes_n_id bigint NOT NULL,
      osm_base_w_id bigint NOT NULL
    );
    FOR n IN 1..(SELECT count(*) AS count FROM node_groups) LOOP
        INSERT INTO
            osm_changes_rec_w_ids_new
        SELECT
            unnest_bigint_array_intersect(osm_base_w.nodes, node_groups.ids) AS osm_changes_n_id,
            osm_base_w.id AS osm_base_w_id
        FROM
            (SELECT * FROM node_groups ORDER BY ids LIMIT 1 OFFSET n - 1) AS node_groups
            JOIN osm_base_w ON
                osm_base_w.nodes && node_groups.ids
        ;
    END LOOP;

    INSERT INTO
        osm_changes_rec_r_ids(osm_changes_n_id, osm_base_r_id)
    SELECT
        unnest(osm_changes_n_ids) AS osm_changes_n_id,
        osm_base_r.id AS osm_base_r_id
    FROM
        (
            SELECT
                array_agg(DISTINCT osm_changes_n_id) AS osm_changes_n_ids,
                osm_base_w_id
            FROM
                osm_changes_rec_w_ids_new
            GROUP BY
                osm_base_w_id
        ) AS osm_changes_rec_w_ids_new
        JOIN osm_base_r ON
            ARRAY[osm_changes_rec_w_ids_new.osm_base_w_id] && osm_base_idx_nodes_members(osm_base_r.members, 'w')
    ON CONFLICT DO NOTHING;

    INSERT INTO osm_changes_rec_w_ids(osm_changes_n_id, osm_base_w_id)
    SELECT * FROM osm_changes_rec_w_ids_new
    ON CONFLICT DO NOTHING;
    DROP TABLE osm_changes_rec_w_ids_new;

    -- Node -> Relations
    INSERT INTO
        osm_changes_rec_r_ids(osm_changes_n_id, osm_base_r_id)
    SELECT
        osm_changes_n.id AS osm_changes_n_id,
        osm_base_r.id AS osm_base_r_id
    FROM
        update_ids AS osm_changes_n
        JOIN osm_base_r ON
            ARRAY[osm_changes_n.id] && osm_base_idx_nodes_members(osm_base_r.members, 'n')
    ON CONFLICT DO NOTHING;

    DELETE FROM osm_changes_update_ids;
    DELETE FROM osm_changes_update_flag;

    DROP TABLE IF EXISTS node_groups;
    DROP TABLE IF EXISTS update_ids;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION osm_changes_rec_update_trigger() RETURNS trigger AS $$
BEGIN
  PERFORM osm_changes_rec_update();
  RETURN NULL;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE TRIGGER osm_changes_insert_log
  AFTER INSERT
  ON osm_changes
  REFERENCING NEW TABLE AS new_rows
  FOR EACH STATEMENT
EXECUTE PROCEDURE osm_changes_update_log();

CREATE OR REPLACE TRIGGER osm_changes_update_log
  AFTER UPDATE
  ON osm_changes
  REFERENCING NEW TABLE AS new_rows
  FOR EACH STATEMENT
EXECUTE PROCEDURE osm_changes_update_log();

DROP TRIGGER IF EXISTS osm_changes_update_trigger ON osm_changes_update_flag;
CREATE CONSTRAINT TRIGGER osm_changes_update_trigger
  AFTER INSERT OR UPDATE
  ON osm_changes_update_flag
  INITIALLY DEFERRED
  FOR EACH ROW
EXECUTE PROCEDURE osm_changes_rec_update_trigger();

-- Force fill of osm_changes_update_ids
INSERT INTO osm_changes_update_ids(id) SELECT id FROM osm_changes WHERE objtype = 'n' AND NOT deleted ON CONFLICT (id) DO NOTHING;
INSERT INTO osm_changes_update_flag(flag) VALUES (true) ON CONFLICT (flag) DO NOTHING;
SELECT osm_changes_rec_update();


DROP VIEW IF EXISTS osm_changes_rec CASCADE;
CREATE OR REPLACE VIEW osm_changes_rec AS
WITH
osm_changes AS (
  SELECT
    *,
    false AS synthetic_from_base
  FROM
    osm_changes

  UNION ALL

  -- osm_changes node to osm_base_w
  SELECT
    'w' AS objtype,
    _.id,
    _.version,
    false AS deleted,
    osm_changes.changeset_id,
    osm_changes.created,
    osm_changes.uid,
    _.tags,
    NULL AS lon,
    NULL AS lat,
    _.nodes,
    NULL AS members,
    false AS cibled,
    osm_changes.locha_id,
    osm_changes.cc_id,
    true AS synthetic_from_base
  FROM
    osm_changes_rec_w_ids
    JOIN osm_changes ON
      osm_changes.objtype = 'n' AND
      osm_changes.id = osm_changes_rec_w_ids.osm_changes_n_id
    JOIN osm_base_w AS _ ON
      osm_changes_rec_w_ids.osm_base_w_id = _.id

  UNION ALL

  -- osm_changes node to osm_base_r
  SELECT
    'r' AS objtype,
    _.id,
    _.version,
    false AS deleted,
    osm_changes.changeset_id,
    osm_changes.created,
    osm_changes.uid,
    _.tags,
    NULL AS lon,
    NULL AS lat,
    NULL AS nodes,
    _.members,
    false AS cibled,
    osm_changes.locha_id,
    osm_changes.cc_id,
    true AS synthetic_from_base
  FROM
    osm_changes_rec_r_ids
    JOIN osm_changes ON
      osm_changes.objtype = 'n' AND
      osm_changes.id = osm_changes_rec_r_ids.osm_changes_n_id
    JOIN osm_base_r AS _ ON
      osm_changes_rec_r_ids.osm_base_r_id = _.id
)
SELECT DISTINCT ON (objtype, id)
  *
FROM
  osm_changes
ORDER BY
  objtype,
  id,
  version DESC
;

DROP VIEW IF EXISTS osm_changes_geom_nodes CASCADE;
CREATE OR REPLACE VIEW osm_changes_geom_nodes AS
  SELECT
    cc_id,
    objtype,
    id,
    version,
    deleted,
    changeset_id,
    created,
    uid,
    tags,
    lon,
    lat,
    nodes,
    members,
    ST_SetSRID(ST_MakePoint(lon, lat), 4326) AS geom,
    cibled,
    locha_id,
    synthetic_from_base
  FROM
    osm_changes_rec
  WHERE
    objtype = 'n'
;


DROP VIEW IF EXISTS osm_changes_geom_ways CASCADE;
CREATE OR REPLACE VIEW osm_changes_geom_ways AS
WITH
with_geom AS (
  SELECT
    ways.cc_id,
    ways.objtype,
    ways.id,
    ways.version,
    ways.deleted,
    ways.changeset_id,
    ways.created,
    ways.uid,
    ways.tags,
    ways.lon,
    ways.lat,
    ways.nodes,
    ways.members,
    CASE WHEN array_length(array_agg(coalesce(c_nodes.geom, b_nodes.geom) ORDER BY index) FILTER (WHERE coalesce(c_nodes.geom, b_nodes.geom) IS NOT NULL), 1) > 0 THEN
      ST_SetSRID(ST_RemoveRepeatedPoints(ST_MakeLine(array_agg(coalesce(c_nodes.geom, b_nodes.geom) ORDER BY index) FILTER (WHERE coalesce(c_nodes.geom, b_nodes.geom) IS NOT NULL))), 4326)
    END AS geom,
    ways.cibled,
    ways.nodes[1] = ways.nodes[array_length(ways.nodes, 1)] AS is_closed,
    ways.locha_id,
    ways.synthetic_from_base
  FROM
    osm_changes_rec AS ways
    LEFT JOIN unnest(nodes) WITH ORDINALITY AS way_nodes(node_id, index) ON
      ways.deleted = false
    LEFT JOIN osm_changes_geom_nodes AS c_nodes ON
      c_nodes.objtype = 'n' AND
      c_nodes.id = way_nodes.node_id
    LEFT JOIN osm_base_n AS b_nodes ON
      c_nodes.id IS NULL AND
      b_nodes.id = way_nodes.node_id
  WHERE
    ways.objtype = 'w'
  GROUP BY
    ways.cc_id,
    ways.objtype,
    ways.id,
    ways.version,
    ways.deleted,
    ways.changeset_id,
    ways.created,
    ways.uid,
    ways.tags,
    ways.lon,
    ways.lat,
    ways.nodes,
    ways.members,
    ways.cibled,
    ways.locha_id,
    ways.nodes[1] = ways.nodes[array_length(ways.nodes, 1)],
    ways.synthetic_from_base
)
SELECT
  cc_id,
  objtype,
  id,
  version,
  deleted,
  changeset_id,
  created,
  uid,
  tags,
  lon,
  lat,
  nodes,
  members,
  CASE
    WHEN ST_NPoints(geom) = 1 OR ST_Length(geom) = 0 THEN
      -- Force ways with only one node to be a point
      ST_PointN(geom, 1)
    WHEN is_closed AND NOT ST_IsClosed(geom) THEN
      -- Force initialy closed ways to be closed
      ST_AddPoint(geom, ST_PointN(geom, 1))
    ELSE
      geom
  END AS geom,
  cibled,
  locha_id,
  synthetic_from_base
FROM
  with_geom
;

DROP VIEW IF EXISTS osm_changes_geom_relations CASCADE;
CREATE OR REPLACE VIEW osm_changes_geom_relations AS
  SELECT
    osm_changes.cc_id,
    osm_changes.objtype,
    osm_changes.id,
    osm_changes.version,
    osm_changes.deleted,
    osm_changes.changeset_id,
    osm_changes.created,
    osm_changes.uid,
    osm_changes.tags,
    osm_changes.lon,
    osm_changes.lat,
    osm_changes.nodes,
    osm_changes.members,
    ST_LineMerge(ST_Collect(
        coalesce(
            ways_change.geom,
            ways.geom
        )
    )) AS geom,
    osm_changes.cibled,
    osm_changes.locha_id,
    osm_changes.synthetic_from_base
  FROM
    (
      SELECT
        osm_changes.*,
        coalesce(nullif(osm_changes.members, '[]'::jsonb), relation.members) AS geom_members
      FROM
        osm_changes_rec AS osm_changes
        LEFT JOIN osm_base_r AS relation ON
          -- In case relation is delete and also the members, get the geometry from the base version
          osm_changes.deleted = true AND
          relation.id = osm_changes.id
    ) AS osm_changes
    LEFT JOIN LATERAL jsonb_to_recordset(geom_members) AS relations_members(ref bigint, role text, type text) ON
      type = 'w'
    LEFT JOIN osm_base_w AS ways ON
      ways.id = relations_members.ref
    LEFT JOIN osm_changes_geom_ways AS ways_change ON
      ways_change.objtype = 'w' AND
      ways_change.id = relations_members.ref
  WHERE
    osm_changes.objtype = 'r'
  GROUP BY
    osm_changes.cc_id,
    osm_changes.objtype,
    osm_changes.id,
    osm_changes.version,
    osm_changes.deleted,
    osm_changes.changeset_id,
    osm_changes.created,
    osm_changes.uid,
    osm_changes.tags,
    osm_changes.lon,
    osm_changes.lat,
    osm_changes.nodes,
    osm_changes.members,
    osm_changes.cibled,
    osm_changes.locha_id,
    osm_changes.synthetic_from_base
;

DROP VIEW IF EXISTS osm_changes_geom CASCADE;
CREATE OR REPLACE VIEW osm_changes_geom AS
SELECT * FROM osm_changes_geom_nodes
UNION ALL
SELECT * FROM osm_changes_geom_ways
UNION ALL
SELECT * FROM osm_changes_geom_relations
;
