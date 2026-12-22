-- ============================================================
-- 028_claim_contract.sql — one claim model, three typed homes
--
-- THE PROBLEM THIS SETTLES
-- ========================
-- By 2026-12-22 this platform had three places where a source says
-- something about a subject, built months apart and drifting:
--
--   cost_claims (021)            money. The fullest model: subject,
--                                metric, value, as_of, published,
--                                method, derivation_basis, source,
--                                source_url, confidence,
--                                confidence_basis
--   satellite_attribution (012)  per object/field/source, text values,
--                                match_method, source_confidence,
--                                observed_at. Filled by seed_gcat
--   satellite_specs (024/025)    per object/source, TYPED columns,
--                                as_of_date, source_file. Filled by
--                                seed_gcat_specs
--
-- The newest of the three carries the least provenance, because it was
-- built in an afternoon to get a chart working. That is the wrong
-- direction of travel, and the stated plan — one database fed by news,
-- company, technology and government sources, with the truth of each
-- assessable — cannot be built on three models that disagree about
-- what a claim is.
--
-- THE CONTRACT, TAKEN FROM cost_claims RATHER THAN INVENTED
-- =========================================================
-- 021 already got this right and its constraints are the definition.
-- Every table that records what a source says must carry:
--
--   as_of_date        the date the claim is ABOUT
--   published_date    when it was said. The two differ, and AD-122 is
--                     what happens when that distinction is lost
--   method            published | derived | inferred |
--                     reported_secondhand
--   derivation_basis  REQUIRED when method is derived or inferred
--   source            who said it
--   source_url        where, precisely enough to re-read
--   confidence        0..1, optional
--   confidence_basis  REQUIRED whenever confidence is set (AD-052:
--                     a score without a basis is a number pretending
--                     to be a judgement)
--
-- WHY NOT ONE TABLE FOR EVERYTHING
-- ================================
-- Considered and rejected for now. A single claims table would turn
-- 16,049 spec rows into roughly 130,000 attribute rows, force every
-- numeric value through TEXT or a units column, and make the chart's
-- log-scale query a pivot. The typing is load-bearing.
--
-- So: three physical homes, justified by what their values ARE, and
-- one model across them. `claims` below is the union that makes
-- "everything anyone has said about this object" a single query, and
-- the contract is what keeps the union honest.
--
-- A NOTE ON HOW THIS MIGRATION WAS FIRST VERIFIED, AND WRONGLY
-- =============================================================
-- The first version was checked against a test cluster whose
-- satellite_attribution row had source_confidence NULL. A rule about
-- "confidence without a basis" cannot fire on a NULL, so the check
-- passed against data incapable of violating it, and the real
-- database rejected the migration on its first run. The backfill
-- below is the fix; the lesson is that a constraint is only verified
-- by a row that could break it.
--
-- WHAT MAKES THIS A SPINE RATHER THAN A SUGGESTION
-- ================================================
-- A test — not this comment. tests/test_claim_contract.py reads the
-- migrations and asserts every claim-bearing table carries these
-- columns and these constraints. AD-128: a lesson written down does
-- not transfer to new code; a lesson written as a test does. The next
-- claim table someone adds fails that test until it complies.
-- ============================================================

-- ---------- satellite_specs: the furthest behind ----------

ALTER TABLE satellite_specs
    ADD COLUMN IF NOT EXISTS published_date DATE,
    ADD COLUMN IF NOT EXISTS method TEXT NOT NULL DEFAULT 'published',
    ADD COLUMN IF NOT EXISTS derivation_basis TEXT,
    ADD COLUMN IF NOT EXISTS source_url TEXT,
    ADD COLUMN IF NOT EXISTS confidence NUMERIC(3,2),
    ADD COLUMN IF NOT EXISTS confidence_basis TEXT;

-- 'published' is the right default for the rows already there: GCAT
-- and UCS are published catalogues, read verbatim. It would be the
-- WRONG default for a value a news story implied, which is exactly why
-- the column exists before that source does.
ALTER TABLE satellite_specs DROP CONSTRAINT IF EXISTS specs_method;
ALTER TABLE satellite_specs ADD CONSTRAINT specs_method CHECK (
    method IN ('published','derived','inferred','reported_secondhand'));

ALTER TABLE satellite_specs DROP CONSTRAINT IF EXISTS specs_needs_basis;
ALTER TABLE satellite_specs ADD CONSTRAINT specs_needs_basis CHECK (
    method NOT IN ('derived','inferred')
    OR (derivation_basis IS NOT NULL
        AND length(btrim(derivation_basis)) > 0));

ALTER TABLE satellite_specs DROP CONSTRAINT IF EXISTS specs_confidence;
ALTER TABLE satellite_specs ADD CONSTRAINT specs_confidence CHECK (
    (confidence IS NULL AND confidence_basis IS NULL)
    OR (confidence IS NOT NULL
        AND confidence >= 0 AND confidence <= 1
        AND confidence_basis IS NOT NULL
        AND length(btrim(confidence_basis)) > 0));

-- ---------- satellite_attribution ----------
--
-- `source_confidence` and `match_method` are NOT renamed. Renaming
-- them would break writer.py's _ATTRIBUTION_COLUMNS and seed_gcat in
-- the same commit as a schema change, and a rename that touches live
-- writers to tidy a name is a bad trade. They keep their names; the
-- contract columns join them.

ALTER TABLE satellite_attribution
    ADD COLUMN IF NOT EXISTS as_of_date DATE,
    ADD COLUMN IF NOT EXISTS published_date DATE,
    ADD COLUMN IF NOT EXISTS method TEXT NOT NULL DEFAULT 'published',
    ADD COLUMN IF NOT EXISTS derivation_basis TEXT,
    ADD COLUMN IF NOT EXISTS source_url TEXT,
    ADD COLUMN IF NOT EXISTS confidence_basis TEXT;

ALTER TABLE satellite_attribution DROP CONSTRAINT IF EXISTS attr_method;
ALTER TABLE satellite_attribution ADD CONSTRAINT attr_method CHECK (
    method IN ('published','derived','inferred','reported_secondhand'));

ALTER TABLE satellite_attribution
    DROP CONSTRAINT IF EXISTS attr_needs_basis;
ALTER TABLE satellite_attribution ADD CONSTRAINT attr_needs_basis CHECK (
    method NOT IN ('derived','inferred')
    OR (derivation_basis IS NOT NULL
        AND length(btrim(derivation_basis)) > 0));

-- ---------- the rows that already exist ----------
--
-- FIRST ATTEMPT FAILED HERE, AND THE REASON IS WORTH KEEPING.
--
-- 028 was verified against a test cluster into which a
-- satellite_attribution row had been inserted with source_confidence
-- NULL. The confidence rule cannot fire on a NULL, so the check was
-- proved against a row incapable of breaking it. Against the real
-- database it aborted at once:
--
--     check constraint "attr_confidence" ... is violated by some row
--
-- seed_gcat writes GCAT_CONFIDENCE = 0.95 on every claim and
-- seed_satcat writes 1.0, both without a basis, because until now
-- there was no column to put one in.
--
-- THE REASONING EXISTS. IT IS JUST IN THE WRONG PLACE.
--
-- Both numbers are argued in code comments. That is exactly what the
-- contract is for: a score's justification belongs in the row, where
-- someone reading the claim can see it, not in a source file they
-- would have to go and find. So these backfills do not invent a
-- rationale - they move the one already written down.

UPDATE satellite_attribution SET confidence_basis =
    'Curated secondary catalogue joined exactly on NORAD catalogue '
    'number. Not 1.0 because SATCAT wins where both supply a field; '
    'not lower because an exact join carries none of the '
    'false-positive risk that earns a name-matched source its '
    'discount. Argued at seed_gcat.GCAT_CONFIDENCE; moved into the '
    'row by 028.'
WHERE source = 'gcat'
  AND source_confidence IS NOT NULL
  AND confidence_basis IS NULL;

UPDATE satellite_attribution SET confidence_basis =
    'Exact join on NORAD catalogue number against the primary '
    'catalogue, with no name matching and therefore no false-positive '
    'risk. Set at seed_satcat; moved into the row by 028.'
WHERE source = 'celestrak_satcat'
  AND source_confidence IS NOT NULL
  AND confidence_basis IS NULL;

-- Any other source: the number is kept and the ABSENCE of a stated
-- reason is recorded as the reason. That is honest, greppable, and
-- better than either discarding a score or inventing a justification
-- for it (AD-052, AD-115).
UPDATE satellite_attribution SET confidence_basis =
    'Score recorded before 028 required a basis, by a seeder that '
    'stated none. The number is kept and its lack of stated reasoning '
    'is recorded rather than filled in.'
WHERE source_confidence IS NOT NULL
  AND confidence_basis IS NULL;

ALTER TABLE satellite_attribution
    DROP CONSTRAINT IF EXISTS attr_confidence;
ALTER TABLE satellite_attribution ADD CONSTRAINT attr_confidence CHECK (
    (source_confidence IS NULL AND confidence_basis IS NULL)
    OR (source_confidence IS NOT NULL
        AND source_confidence >= 0 AND source_confidence <= 1
        AND confidence_basis IS NOT NULL
        AND length(btrim(confidence_basis)) > 0));

-- ---------- one question, one query ----------
--
-- "What has anyone ever said about this object, and how much should I
-- trust each of them." Before this, that question needed three
-- queries and a reader who knew all three shapes existed.
--
-- Numeric spec values are unpivoted to the five attributes a reader
-- actually asks for. The rest stay reachable in satellite_specs; this
-- view is for cross-source comparison, not for replacing the typed
-- tables.

DROP VIEW IF EXISTS claims;

CREATE VIEW claims
WITH (security_invoker = true) AS
SELECT
    'object'::text                     AS subject_kind,
    a.norad_id::text                   AS subject_id,
    a.field                            AS attribute,
    NULL::numeric                      AS value_num,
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
