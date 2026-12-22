-- ============================================================
-- 027_power_basis.sql — what a power figure is a figure OF
--
-- UCS's User Guide defines Power as "the amount of useable electric
-- power produced by the satellite, often by solar panels, given in
-- watts", and says the power produced "typically decreases over time".
-- A value may carry (BOL) or (EOL): beginning or end of the planned
-- lifetime.
--
-- Measured in the 2023-05-01 file before loading it: 579 of 7,564
-- satellites carry a power figure at all, and 22 of those 579 state a
-- basis — 20 EOL, 2 BOL. For one spacecraft those are two different
-- numbers, and the old path stored the digits and discarded the word.
-- The column would then hold some best-case and some worst-case values
-- with nothing to tell them apart: AD-122's defect exactly, where the
-- value survived and its meaning did not.
--
-- 557 of the 579 state nothing, and the guide does not say whether an
-- unqualified figure is BOL, EOL or neither. Those stay NULL here
-- rather than being assumed to be either (AD-115: no invented
-- vocabulary).
--
-- WHY THIS IS WORTH A MIGRATION FOR 22 ROWS
-- =========================================
-- It is not really about the 22. It is that the column as it stands
-- claims a single meaning for a figure whose meaning the source only
-- sometimes states. Adding the basis makes the 557 explicitly
-- *unspecified* instead of implicitly comparable, which is the honest
-- shape and costs one nullable column.
--
-- NOT ADDED TO satellite_quadrant. That view feeds the mass x span
-- chart, which does not plot power — and at 7.7% coverage power is not
-- plottable anyway. When it becomes so, exposing it there is one more
-- migration and the data will already be correct.
-- ============================================================

ALTER TABLE satellite_specs
    ADD COLUMN IF NOT EXISTS power_watts_basis TEXT;

CREATE OR REPLACE VIEW satellite_specs_resolved
WITH (security_invoker = true) AS
SELECT
    norad_id,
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
    coalesce(max(power_watts) FILTER (WHERE data_source = 'ucs'),
             max(power_watts) FILTER (WHERE data_source = 'gcat'))
        AS power_watts,
    CASE
        WHEN max(power_watts) FILTER (WHERE data_source = 'ucs')
             IS NOT NULL THEN 'ucs'
        WHEN max(power_watts) FILTER (WHERE data_source = 'gcat')
             IS NOT NULL THEN 'gcat'
    END AS power_watts_source,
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
    -- CORRECTED: UCS carries "Class of Orbit" explicitly. GCAT does not
    -- carry a class at all, only geometry, which goes to orbit_type.
    coalesce(max(orbit_class)      FILTER (WHERE data_source = 'ucs'),
             max(orbit_class)      FILTER (WHERE data_source = 'gcat'))
        AS orbit_class,
    coalesce(max(orbit_type)       FILTER (WHERE data_source = 'gcat'),
             max(orbit_type)       FILTER (WHERE data_source = 'ucs'))
        AS orbit_type,
    min(as_of_date) AS oldest_as_of,
    max(as_of_date) AS newest_as_of,
    array_agg(DISTINCT data_source ORDER BY data_source) AS sources,
    count(*) AS source_count,
    -- Appended here, not placed beside power_watts, because
    -- CREATE OR REPLACE VIEW may only add columns at the END.
    -- Reordering would mean dropping the view and everything that
    -- depends on it, which is a worse trade than an odd column
    -- order.
    coalesce(max(power_watts_basis) FILTER (WHERE data_source = 'ucs'),
             max(power_watts_basis) FILTER (WHERE data_source = 'gcat'))
        AS power_watts_basis
FROM satellite_specs
GROUP BY norad_id;
