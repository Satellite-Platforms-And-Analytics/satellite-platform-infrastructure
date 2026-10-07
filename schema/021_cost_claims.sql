-- ============================================================
-- 021_cost_claims.sql — the money claim layer
--
-- AD-100  Money is accumulated as claims and resolved by views.
--         There is no `cost` column on organizations, technologies or
--         satellites, and there never will be.
-- AD-101  A claim's LEVEL is part of its key, across two hierarchies
--         that do not nest: technical and business.
-- AD-102  A roll-up is an inference carrying coverage. Nothing in this
--         migration sums anything — the aggregate machinery waits for a
--         decomposition table, and recording the level now is what makes
--         that possible later.
--
-- Shape borrowed from satellite_attribution (AD-077): every claim is
-- kept, including the losing one, because a disagreement that survives
-- the pass that found it is data.
-- ============================================================

-- Fail fast rather than apply half of this. 020 taught the lesson: it
-- depended on the pipeline role and announced that on statement 17.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pipeline') THEN
        RAISE EXCEPTION
            'role "pipeline" does not exist — apply 019_pipeline_role.sql first. Nothing in 021 has been applied.';
    END IF;
END $$;


-- ── The claim ─────────────────────────────────────────────────────────

CREATE TABLE IF NOT EXISTS cost_claims (
    id                BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    -- WHAT the money is about, and AT WHAT LEVEL. The level is not a
    -- label on the row; it is part of what makes the row mean anything.
    -- A column mixing a launch vehicle's price with a valve's price
    -- groups silently and wrongly — AD-086's defect, in a domain where
    -- the numbers are larger and the error is harder to see.
    subject_kind      TEXT NOT NULL,
    subject_id        TEXT NOT NULL,
    subject_label     TEXT NOT NULL,          -- as the source named it

    -- WHICH tree. Derived, never typed: the two hierarchies must not be
    -- conflated, and a tier decided in two places is a tier two surfaces
    -- can disagree about (AD-091's reasoning).
    hierarchy         TEXT GENERATED ALWAYS AS (
        CASE WHEN subject_kind IN ('system_of_systems','system','subsystem',
                                   'assembly','part')
             THEN 'technical'
             WHEN subject_kind IN ('enterprise','business_area','programme',
                                   'contract','line_item')
             THEN 'business'
             ELSE 'unknown' END) STORED,

    metric            TEXT NOT NULL,
    value             NUMERIC(20,2) NOT NULL,

    -- Currency and vintage are part of the value, not metadata about it.
    -- $50M in 2015 USD is not $50M in 2026 USD.
    currency          CHAR(3) NOT NULL,
    as_of_date        DATE NOT NULL,          -- the date the claim is ABOUT
    published_date    DATE NOT NULL,          -- when it was said

    -- A claim about a date later than its publication is a forecast.
    -- Derived so nobody has to remember to tick a box.
    is_forecast       BOOLEAN GENERATED ALWAYS AS
                          (as_of_date > published_date) STORED,

    method            TEXT NOT NULL,
    derivation_basis  TEXT,                   -- required when inferred

    source            TEXT NOT NULL,
    source_url        TEXT,

    confidence        NUMERIC(3,2),
    confidence_basis  TEXT,                   -- AD-052: a score needs a basis

    -- An ATTRIBUTE, never the spine (AD-085). Most claims will not join.
    organization_code TEXT REFERENCES organizations(code),

    created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    last_seen_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Constraints are dropped first: ADD CONSTRAINT has no IF NOT EXISTS,
-- so only a preceding DROP makes this file repeatable.
ALTER TABLE cost_claims DROP CONSTRAINT IF EXISTS cost_claims_subject_kind;
ALTER TABLE cost_claims ADD CONSTRAINT cost_claims_subject_kind CHECK (
    subject_kind IN (
        -- technical decomposition
        'system_of_systems','system','subsystem','assembly','part',
        -- business decomposition
        'enterprise','business_area','programme','contract','line_item'));

ALTER TABLE cost_claims DROP CONSTRAINT IF EXISTS cost_claims_hierarchy_known;
-- The generated column cannot produce 'unknown' while the CHECK above
-- holds. This asserts that, so adding a kind to one list and forgetting
-- the other fails loudly instead of silently filing rows as 'unknown'.
ALTER TABLE cost_claims ADD CONSTRAINT cost_claims_hierarchy_known
    CHECK (hierarchy IN ('technical','business'));

ALTER TABLE cost_claims DROP CONSTRAINT IF EXISTS cost_claims_metric;
ALTER TABLE cost_claims ADD CONSTRAINT cost_claims_metric CHECK (
    metric IN ('contract_obligated','contract_potential','programme_cost',
               'unit_price','price_per_kg','rd_spend','revenue',
               'market_cap','opex_annual'));

ALTER TABLE cost_claims DROP CONSTRAINT IF EXISTS cost_claims_method;
ALTER TABLE cost_claims ADD CONSTRAINT cost_claims_method CHECK (
    method IN ('published','derived','inferred','reported_secondhand'));

ALTER TABLE cost_claims DROP CONSTRAINT IF EXISTS cost_claims_currency_shape;
ALTER TABLE cost_claims ADD CONSTRAINT cost_claims_currency_shape
    CHECK (currency ~ '^[A-Z]{3}$');

-- An inference without a stated basis is a made-up number with a
-- decimal point (AD-102).
ALTER TABLE cost_claims DROP CONSTRAINT IF EXISTS cost_claims_inference_needs_basis;
ALTER TABLE cost_claims ADD CONSTRAINT cost_claims_inference_needs_basis CHECK (
    method NOT IN ('derived','inferred')
    OR (derivation_basis IS NOT NULL AND length(btrim(derivation_basis)) > 0));

-- Both or neither, the shape used by research_org_match_complete.
ALTER TABLE cost_claims DROP CONSTRAINT IF EXISTS cost_claims_confidence_complete;
ALTER TABLE cost_claims ADD CONSTRAINT cost_claims_confidence_complete CHECK (
    (confidence IS NULL AND confidence_basis IS NULL)
    OR (confidence IS NOT NULL
        AND confidence BETWEEN 0 AND 1
        AND confidence_basis IS NOT NULL
        AND length(btrim(confidence_basis)) > 0));

-- One claim per source per subject per metric per vintage. A source
-- restating the same figure updates in place; a source changing its mind
-- about a different as_of date is a new claim, and both are kept.
CREATE UNIQUE INDEX IF NOT EXISTS cost_claims_natural_key
    ON cost_claims (subject_kind, subject_id, metric, source, as_of_date);

CREATE INDEX IF NOT EXISTS cost_claims_subject
    ON cost_claims (subject_kind, subject_id);
CREATE INDEX IF NOT EXISTS cost_claims_org
    ON cost_claims (organization_code) WHERE organization_code IS NOT NULL;


-- ── RLS: a GRANT without a policy leaves UPDATEs matching zero rows ───
-- and an UPDATE that matches nothing is not an error (AD-088).

ALTER TABLE cost_claims ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read cost_claims" ON cost_claims;
CREATE POLICY "Public read cost_claims"
    ON cost_claims FOR SELECT USING (true);

DROP POLICY IF EXISTS "pipeline writes cost_claims" ON cost_claims;
CREATE POLICY "pipeline writes cost_claims"
    ON cost_claims FOR ALL TO pipeline USING (true) WITH CHECK (true);

GRANT SELECT, INSERT, UPDATE ON cost_claims TO pipeline;
REVOKE DELETE, TRUNCATE ON cost_claims FROM pipeline;


-- ── Resolution: what confidence WOULD choose ──────────────────────────
-- Deliberately not the same thing as "the truth". satellite_attribution
-- draws the same distinction with most_confident_value.

DROP VIEW IF EXISTS cost_claims_resolved;
CREATE VIEW cost_claims_resolved
WITH (security_invoker = true) AS
SELECT DISTINCT ON (subject_kind, subject_id, metric)
    subject_kind,
    subject_id,
    subject_label,
    hierarchy,
    metric,
    value,
    currency,
    as_of_date,
    published_date,
    is_forecast,
    method,
    source,
    confidence,
    organization_code
FROM cost_claims
ORDER BY subject_kind, subject_id, metric,
         -- a published figure beats a derived one at equal confidence
         (method = 'published') DESC,
         confidence DESC NULLS LAST,
         as_of_date DESC;

GRANT SELECT ON cost_claims_resolved TO pipeline;

-- Disagreement is a product surface here, not a debugging aid.
DROP VIEW IF EXISTS cost_claim_conflicts;
CREATE VIEW cost_claim_conflicts
WITH (security_invoker = true) AS
SELECT
    subject_kind,
    subject_id,
    max(subject_label)              AS subject_label,
    metric,
    currency,
    count(*)                        AS claim_count,
    count(DISTINCT source)          AS source_count,
    min(value)                      AS low,
    max(value)                      AS high,
    max(value) - min(value)         AS spread,
    CASE WHEN min(value) > 0
         THEN round((max(value) - min(value)) / min(value), 3)
         END                        AS spread_ratio
FROM cost_claims
GROUP BY subject_kind, subject_id, metric, currency
HAVING count(DISTINCT source) > 1
   AND min(value) <> max(value);

GRANT SELECT ON cost_claim_conflicts TO pipeline;

COMMENT ON TABLE cost_claims IS
    'Money as claims, never facts (AD-100). Every claim kept, including '
    'the losing one. The level is part of the key (AD-101). Nothing here '
    'is summed — a roll-up is an inference and needs coverage (AD-102).';
