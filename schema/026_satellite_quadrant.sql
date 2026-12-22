-- ============================================================
-- 026_satellite_quadrant.sql — the chart's own view, and one
--                              correction to 025
--
-- WHY A VIEW AND NOT A QUERY IN THE FRONTEND
-- ==========================================
-- The quadrant needs mass, span, the builder's name, the object's name,
-- its launch date and its object_type. 025's satellite_specs_resolved
-- carries the specs; `satellites` carries the name, the date and the
-- type. A view is how those meet.
--
-- The alternative was measured before being rejected. PostgREST returns
-- at most 1,000 rows per request, so the frontend would page. Against
-- the resolved view alone that is 16 requests for the specs plus 16 more
-- for the names and types, joined in the browser - 32 round trips to
-- draw one chart, and a client-side join over two independently paged
-- result sets, which is where off-by-one bugs live. Against this view it
-- is 16 requests and no join.
--
-- It also filters to rows that can actually be plotted - both a mass and
-- a span - because that is what "the chart's points" means, and a NULL
-- that travels to the browser only to be dropped there is bandwidth
-- spent to reach the same answer.
--
-- object_type is EXPOSED, NOT FILTERED. Of the 16,043 plottable rows,
-- 15,944 are payloads, 96 are rocket bodies and 3 are debris. A rocket
-- stage has a mass and a span and belongs on no chart about the space
-- industry, so the chart filters to PAYLOAD - but that is the chart's
-- decision to state, not the schema's to bury. Someone asking "how
-- heavy are spent upper stages" is asking a real question of the same
-- data.
--
-- THE ESTIMATE BOOLEANS
-- ====================
-- GCAT flags a figure it has estimated with '?', documented as good to
-- about 20 percent. Measured on what is loaded: 1,915 of 15,944 payload
-- masses, 12.0%. A chart that draws those identically to measured
-- values asserts a precision nobody claimed, so the flag is carried all
-- the way to the view as a boolean the renderer cannot overlook.
--
-- The raw flag is kept beside it. '?' is the only value GCAT's
-- documentation defines and the survey reports what actually occurs, so
-- a second meaning arriving later must not find the raw character
-- already thrown away.
--
-- THE CORRECTION TO 025
-- ====================
-- 025 named GCAT as the PREFERRED source for orbit_class. GCAT cannot
-- supply it: its OpOrbit is geometry (LEO/S, LLEO/I, GEO/ID) and
-- seed_gcat.py maps that to orbit_type deliberately, because SATCAT's
-- ORBIT_TYPE is a disposition and not geometry. Deriving a CLASS means
-- deciding whether 'LLEO' is 'LEO', a mapping nobody has written down,
-- and inventing one would be AD-115. UCS carries "Class of Orbit"
-- explicitly and is the real source, so the preference is flipped here.
--
-- Found by the test added for AD-131, which asserts that every column
-- the view names GCAT as preferred source for is one the GCAT seeder
-- writes. It found this on its first run, which is the point of it.
-- ============================================================

-- ---------- 025's orbit_class preference, corrected ----------
--
-- CREATE OR REPLACE keeps the column list and order identical, so this
-- changes which source wins and nothing else.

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
    count(*) AS source_count
FROM satellite_specs
GROUP BY norad_id;

-- ---------- the chart's view ----------

DROP VIEW IF EXISTS satellite_quadrant;

CREATE VIEW satellite_quadrant
WITH (security_invoker = true) AS
SELECT
    s.norad_id,
    s.name,
    s.object_type,
    s.launch_date,
    extract(year FROM s.launch_date)::int   AS launch_year,
    s.country_code,
    r.launch_mass_kg,
    r.launch_mass_flag,
    (r.launch_mass_flag = '?')              AS mass_is_estimate,
    r.span_m,
    r.span_flag,
    (r.span_flag = '?')                     AS span_is_estimate,
    r.diameter_m,
    r.length_m,
    r.shape,
    r.bus,
    r.contractor,
    r.contractor_code,
    r.power_watts,
    r.orbit_class,
    r.orbit_type,
    r.oldest_as_of,
    r.newest_as_of,
    r.sources
FROM satellite_specs_resolved r
JOIN satellites s USING (norad_id)
WHERE r.launch_mass_kg IS NOT NULL
  AND r.span_m IS NOT NULL;

GRANT SELECT ON satellite_quadrant TO anon;

GRANT SELECT ON satellite_quadrant TO pipeline;
