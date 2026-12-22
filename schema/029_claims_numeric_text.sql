-- ============================================================
-- 029_claims_numeric_text.sql — the spine could not compare
--
-- WHAT check_claims.py REPORTED, AND WHY IT WAS WRONG
-- ===================================================
-- First run against the real database, 2026-12-22:
--
--     subject+attribute pairs carried by >1 source: 85,452
--       apogee_km, perigee_km, inclination_deg, period_min,
--       launch_date  — all from celestrak_satcat AND gcat
--
--     WHERE SOURCES DISAGREE
--       No numeric attribute has two sources giving two different
--       values.
--
-- Two independent catalogues agreeing to the decimal on 85,452
-- orbital measurements is not credible, and they did not. 028's
-- `claims` view mapped satellite_attribution's TEXT `value` to
-- value_text and set value_num to NULL, so **401,515 of the 402,010
-- claims in the spine were invisible to every numeric comparison** —
-- the one capability the spine was built for.
--
-- The report then said sources agree, when the truth was that no
-- comparison had been attempted. AD-112's shape: an empty result
-- stating a falsehood confidently, and AD-116's rule broken — an
-- unchecked thing reported as a result.
--
-- The tell was already on screen. One section counted 85,452
-- comparable pairs and the next found zero disagreements among them.
-- A design where those two numbers can contradict each other is the
-- defect; check_claims.py now reports how many pairs were actually
-- COMPARABLE before it reports how many disagreed, so the two cannot
-- part company again without saying so.
--
-- WHY A REGEX AND NOT A CAST
-- ==========================
-- `value` holds operator names and purposes as well as numbers, and
-- PostgreSQL has no TRY_CAST: a bare ::numeric would abort the view
-- on the first row reading 'NASA/Roscosmos'. The pattern admits only
-- an optionally signed decimal, so a value that is not a number stays
-- in value_text alone, which is where it belongs.
--
-- value_text is still populated for every attribution row, number or
-- not. The numeric column is an ADDITION, so nothing that reads the
-- text loses anything.
-- ============================================================

DROP VIEW IF EXISTS claims;

CREATE VIEW claims
WITH (security_invoker = true) AS
SELECT
    'object'::text                     AS subject_kind,
    a.norad_id::text                   AS subject_id,
    a.field                            AS attribute,
    -- A numeric claim written as text is still a numeric claim.
    CASE WHEN a.value ~ '^\s*-?[0-9]+(\.[0-9]+)?\s*$'
         THEN btrim(a.value)::numeric END  AS value_num,
    NULL::text                         AS unit,
    a.value                            AS value_text,
    a.as_of_date,
    a.published_date,
    a.method,
    a.derivation_basis,
    a.source,
    a.source_url,
    a.source_confidence::numeric       AS confidence,
    a.confidence_basis,
    a.observed_at                      AS recorded_at
FROM satellite_attribution a

UNION ALL

SELECT
    'object'::text,
    s.norad_id::text,
    v.attribute,
    v.value_num,
    v.unit,
    NULL::text,
    s.as_of_date,
    s.published_date,
    s.method,
    s.derivation_basis,
    s.data_source,
    s.source_url,
    s.confidence,
    s.confidence_basis,
    s.last_seen_at
FROM satellite_specs s
CROSS JOIN LATERAL (VALUES
    ('launch_mass_kg', s.launch_mass_kg::numeric, 'kg'),
    ('dry_mass_kg',    s.dry_mass_kg::numeric,    'kg'),
    ('power_watts',    s.power_watts::numeric,    'W'),
    ('span_m',         s.span_m::numeric,         'm'),
    ('diameter_m',     s.diameter_m::numeric,     'm')
) AS v(attribute, value_num, unit)
WHERE v.value_num IS NOT NULL

UNION ALL

SELECT
    c.subject_kind,
    c.subject_id,
    c.metric                           AS attribute,
    c.value                            AS value_num,
    c.currency                         AS unit,
    NULL::text,
    c.as_of_date,
    c.published_date,
    c.method,
    c.derivation_basis,
    c.source,
    c.source_url,
    c.confidence,
    c.confidence_basis,
    NULL::timestamptz
FROM cost_claims c;

GRANT SELECT ON claims TO anon;

GRANT SELECT ON claims TO pipeline;
