-- ============================================================
-- 025_satellite_specs_multisource.sql — one object, several sources
--
-- WHAT 024 GOT WRONG, AND WHAT MADE IT VISIBLE
-- ============================================
-- 024 keyed satellite_specs on norad_id alone. That is one row per
-- object, which is correct for exactly one source and wrong for two.
--
-- It was written believing UCS was the only source of per-object
-- physical data. Checked on 2026-12-22, that is false. GCAT's MAIN
-- catalog, https://planet4589.org/space/gcat/tsv/cat/satcat.tsv,
-- carries Mass, DryMass, TotMass, Length, Diameter, Span, Shape and
-- Manufacturer — each mass and dimension with its own quality flag.
-- This project already downloads GCAT, but only
-- tsv/derived/currentcat.tsv, which is the orbital-elements view and
-- carries none of it. Twenty-three columns, no physical data. The
-- assumption was never tested because the file on disk was the wrong
-- file.
--
-- So the two sources are complementary and neither is redundant:
--
--   GCAT  mass, dimensions, shape, builder. Monthly, so CURRENT, and
--         it covers the post-2023 objects UCS structurally cannot.
--         No power field exists anywhere in GCAT — confirmed against
--         both the object and payload column pages, not assumed.
--
--   UCS   power in watts, users, purpose. Frozen at 2023-05-01 and the
--         ONLY source for power that has been found.
--
-- Under 024's key, loading both would mean one silently overwriting
-- the other, and the loser would be whichever ran second. A 2026 mass
-- and a 2023 power for one satellite are both true and must both be
-- storable.
--
-- The table is empty, so this costs nothing now and would have cost a
-- data migration over ~15,000 rows next week.
--
-- WHY NOT 021'S RESOLVED-VIEW PATTERN, EXACTLY
-- ============================================
-- cost_claims_resolved uses DISTINCT ON to pick the best WHOLE ROW per
-- subject and metric. That is right there: two sources reporting
-- revenue report the same quantity, so one of them wins and the other
-- is redundant.
--
-- Here they report DIFFERENT quantities. Picking GCAT's row for its
-- mass would discard UCS's power, which GCAT does not have at all, and
-- the chart would lose an axis to a view built to help it. So
-- resolution here is PER FIELD, not per row, and the view names which
-- source won each field it resolves.
--
-- A resolved row can therefore mix vintages on purpose — a 2026 mass
-- beside a 2023 power. That is the honest shape of the data and the
-- reason oldest_as_of and newest_as_of are both exposed rather than
-- one as_of_date pretending the row has a single date.
-- ============================================

-- ---------- the key ----------

-- Idempotent, and it refuses to guess. Every other migration here can
-- be re-run, and a bare DROP CONSTRAINT cannot. If the key is neither
-- the one 024 created nor the one this migration creates, something
-- changed it that nobody wrote down, and the right move is to stop
-- rather than to re-key over an unknown state.
DO $$
DECLARE
    cols text;
BEGIN
    SELECT string_agg(a.attname, ',' ORDER BY k.ord)
      INTO cols
      FROM pg_constraint c
      JOIN LATERAL unnest(c.conkey) WITH ORDINALITY AS k(attnum, ord)
             ON true
      JOIN pg_attribute a
             ON a.attrelid = c.conrelid AND a.attnum = k.attnum
     WHERE c.conrelid = 'satellite_specs'::regclass
       AND c.contype = 'p';

    IF cols = 'norad_id' THEN
        ALTER TABLE satellite_specs DROP CONSTRAINT satellite_specs_pkey;
        ALTER TABLE satellite_specs
            ADD PRIMARY KEY (norad_id, data_source);
        RAISE NOTICE 'satellite_specs re-keyed on (norad_id, data_source)';
    ELSIF cols = 'norad_id,data_source' THEN
        RAISE NOTICE 'satellite_specs already keyed on (norad_id, data_source), left alone';
    ELSE
        RAISE EXCEPTION 'satellite_specs has an unexpected primary key (%), refusing to re-key', cols;
    END IF;
END $$;

-- ---------- what GCAT carries and 024 had no column for ----------

ALTER TABLE satellite_specs
    ADD COLUMN IF NOT EXISTS tot_mass_kg REAL
        CHECK (tot_mass_kg IS NULL OR tot_mass_kg > 0),
    ADD COLUMN IF NOT EXISTS length_m REAL
        CHECK (length_m IS NULL OR length_m > 0),
    ADD COLUMN IF NOT EXISTS diameter_m REAL
        CHECK (diameter_m IS NULL OR diameter_m > 0),
    ADD COLUMN IF NOT EXISTS span_m REAL
        CHECK (span_m IS NULL OR span_m > 0),
    ADD COLUMN IF NOT EXISTS shape TEXT,
    ADD COLUMN IF NOT EXISTS contractor_code TEXT,
    ADD COLUMN IF NOT EXISTS bus TEXT,
    ADD COLUMN IF NOT EXISTS motor TEXT;

-- GCAT's quality flags, stored RAW and per field.
--
-- The documentation defines one value: '?' means the figure is an
-- estimate, hopefully good to about 20 percent. It does not enumerate
-- the others, and this project does not invent vocabulary it has not
-- measured (AD-115). The seeder's --survey reports which flag values
-- actually occur and how often, and a boolean or a lookup can be
-- derived once that is known rather than guessed now.
--
-- They matter because an estimated mass must not be plotted as a
-- measured one. A chart that cannot tell them apart is a chart that
-- asserts 20 percent error bars do not exist.
ALTER TABLE satellite_specs
    ADD COLUMN IF NOT EXISTS launch_mass_flag TEXT,
    ADD COLUMN IF NOT EXISTS dry_mass_flag TEXT,
    ADD COLUMN IF NOT EXISTS tot_mass_flag TEXT,
    ADD COLUMN IF NOT EXISTS length_flag TEXT,
    ADD COLUMN IF NOT EXISTS diameter_flag TEXT,
    ADD COLUMN IF NOT EXISTS span_flag TEXT;

CREATE INDEX IF NOT EXISTS idx_specs_mass_span
    ON satellite_specs (launch_mass_kg, span_m);

-- ---------- per-field resolution ----------

DROP VIEW IF EXISTS satellite_specs_resolved;

CREATE VIEW satellite_specs_resolved
WITH (security_invoker = true) AS
SELECT
    norad_id,

    -- Physical measurement: GCAT first because it is monthly and UCS
    -- stopped in 2023. Where GCAT is silent UCS still answers, which is
    -- the whole point of resolving per field.
    coalesce(max(launch_mass_kg) FILTER (WHERE data_source = 'gcat'),
             max(launch_mass_kg) FILTER (WHERE data_source = 'ucs'))
        AS launch_mass_kg,
    CASE
        WHEN max(launch_mass_kg) FILTER (WHERE data_source = 'gcat')
             IS NOT NULL THEN 'gcat'
        WHEN max(launch_mass_kg) FILTER (WHERE data_source = 'ucs')
             IS NOT NULL THEN 'ucs'
    END AS launch_mass_source,
    max(launch_mass_flag) FILTER (WHERE data_source = 'gcat')
        AS launch_mass_flag,

    coalesce(max(dry_mass_kg) FILTER (WHERE data_source = 'gcat'),
             max(dry_mass_kg) FILTER (WHERE data_source = 'ucs'))
        AS dry_mass_kg,
    max(tot_mass_kg) FILTER (WHERE data_source = 'gcat') AS tot_mass_kg,

    max(span_m)     FILTER (WHERE data_source = 'gcat') AS span_m,
    max(span_flag)  FILTER (WHERE data_source = 'gcat') AS span_flag,
    max(diameter_m) FILTER (WHERE data_source = 'gcat') AS diameter_m,
    max(length_m)   FILTER (WHERE data_source = 'gcat') AS length_m,
    max(shape)      FILTER (WHERE data_source = 'gcat') AS shape,
    max(bus)        FILTER (WHERE data_source = 'gcat') AS bus,
    max(motor)      FILTER (WHERE data_source = 'gcat') AS motor,

    -- UCS only. The coalesce is not redundant padding: it states that
    -- if a power source is ever added, UCS is not automatically the
    -- winner, and it keeps this column's shape identical to the others.
    coalesce(max(power_watts) FILTER (WHERE data_source = 'ucs'),
             max(power_watts) FILTER (WHERE data_source = 'gcat'))
        AS power_watts,
    CASE
        WHEN max(power_watts) FILTER (WHERE data_source = 'ucs')
             IS NOT NULL THEN 'ucs'
        WHEN max(power_watts) FILTER (WHERE data_source = 'gcat')
             IS NOT NULL THEN 'gcat'
    END AS power_watts_source,

    -- GCAT's Manufacturer is an OrgCode, UCS's Contractor is free text.
    -- Both are kept: the code joins to organizations, the text is what
    -- a reader recognises, and neither can reconstruct the other.
    coalesce(max(contractor) FILTER (WHERE data_source = 'gcat'),
             max(contractor) FILTER (WHERE data_source = 'ucs'))
        AS contractor,
    max(contractor_code) FILTER (WHERE data_source = 'gcat')
        AS contractor_code,
    CASE
        WHEN max(contractor) FILTER (WHERE data_source = 'gcat')
             IS NOT NULL THEN 'gcat'
        WHEN max(contractor) FILTER (WHERE data_source = 'ucs')
             IS NOT NULL THEN 'ucs'
    END AS contractor_source,
    coalesce(max(contractor_country) FILTER (WHERE data_source = 'ucs'),
             max(contractor_country) FILTER (WHERE data_source = 'gcat'))
        AS contractor_country,

    coalesce(max(users)            FILTER (WHERE data_source = 'ucs'),
             max(users)            FILTER (WHERE data_source = 'gcat'))
        AS users,
    coalesce(max(purpose)          FILTER (WHERE data_source = 'ucs'),
             max(purpose)          FILTER (WHERE data_source = 'gcat'))
        AS purpose,
    coalesce(max(detailed_purpose) FILTER (WHERE data_source = 'ucs'),
             max(detailed_purpose) FILTER (WHERE data_source = 'gcat'))
        AS detailed_purpose,
    coalesce(max(expected_lifetime_yr) FILTER (WHERE data_source = 'ucs'),
             max(expected_lifetime_yr) FILTER (WHERE data_source = 'gcat'))
        AS expected_lifetime_yr,

    coalesce(max(operator)         FILTER (WHERE data_source = 'ucs'),
             max(operator)         FILTER (WHERE data_source = 'gcat'))
        AS operator,
    coalesce(max(operator_country) FILTER (WHERE data_source = 'ucs'),
             max(operator_country) FILTER (WHERE data_source = 'gcat'))
        AS operator_country,
    coalesce(max(orbit_class)      FILTER (WHERE data_source = 'gcat'),
             max(orbit_class)      FILTER (WHERE data_source = 'ucs'))
        AS orbit_class,
    coalesce(max(orbit_type)       FILTER (WHERE data_source = 'gcat'),
             max(orbit_type)       FILTER (WHERE data_source = 'ucs'))
        AS orbit_type,

    -- A resolved row may legitimately mix vintages. Say so, rather
    -- than publishing one date that is true of only part of the row.
    min(as_of_date) AS oldest_as_of,
    max(as_of_date) AS newest_as_of,
    array_agg(DISTINCT data_source ORDER BY data_source) AS sources,
    count(*) AS source_count

FROM satellite_specs
GROUP BY norad_id;

GRANT SELECT ON satellite_specs_resolved TO anon;

GRANT SELECT ON satellite_specs_resolved TO pipeline;
