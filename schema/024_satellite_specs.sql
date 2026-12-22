-- ============================================================
-- 024_satellite_specs.sql — mass, power and who built it
--
-- WHY A SEPARATE TABLE AND NOT COLUMNS ON `satellites`
-- ====================================================
-- `satellites.mass_kg` has existed since 001 and nothing has ever
-- written it. Filling it from UCS would be the obvious move and it is
-- the wrong one.
--
-- `satellites` is the live catalogue: Space-Track and GCAT, refreshed
-- every two hours, with `source` and `last_updated` describing a row
-- that is current. The UCS Satellite Database is a **fixed historical
-- snapshot, current through 2023-05-01** — the source is paused and
-- docs/API_USAGE_POLICY.md records why. Writing a 2023 mass into a
-- column beside a 2026 TLE epoch puts two vintages in one row with
-- nothing to tell them apart, and the first chart built on it would
-- describe 2023 while labelled with today.
--
-- So the snapshot gets its own table, every row carries the date the
-- data is **about**, and that column is NOT NULL. This is the same
-- distinction `cost_claims` draws between `as_of_date` and
-- `published_date`, and the reason that table exists at all.
--
-- WHAT IT UNLOCKS
-- ===============
-- Of the five axes asked for on 2026-12-21 — size, weight, power,
-- capability, cost — this schema held one usable and it was failing:
-- `rcs_size` has 17.6% coverage overall and **0.0% for the 2020s**, so
-- grouping by it is silently an analysis of pre-2020 objects
-- (seed_satcat.py says so at length). UCS carries launch mass, dry
-- mass, power in watts, contractor, users and purpose, which is weight,
-- power, capability and the company tag in one file.
--
-- **Cost is still absent and this does not add it.** `cost_claims`
-- holds enterprise money only — 495 rows, all `subject_kind =
-- 'enterprise'`. A per-object cost would be a `system` claim there, not
-- a column here, and no source for it has been found.
--
-- NO FOREIGN KEY ROWS ARE CREATED BY THE SEEDER
-- =============================================
-- `norad_id` references `satellites`, following 012's rule: attribution
-- is written onto objects that already exist and never creates them.
-- UCS lists objects this catalogue may not carry, and the seeder counts
-- and reports those rather than inventing catalogue entries from a
-- three-year-old file.
-- ============================================================

CREATE TABLE IF NOT EXISTS satellite_specs (
    norad_id          INTEGER PRIMARY KEY
                      REFERENCES satellites (norad_id) ON DELETE CASCADE,

    -- UCS's own identifiers, kept for audit. `ucs_name` will often
    -- differ from `satellites.name`; that disagreement is evidence
    -- about the match, not noise to normalise away.
    cospar_id         TEXT,
    ucs_name          TEXT,

    -- The company tags the quadrant chart needs.
    operator          TEXT,
    operator_country  TEXT,
    contractor        TEXT,
    contractor_country TEXT,

    -- Capability, as UCS classifies it: users is civil / commercial /
    -- government / military (and combinations), purpose is the coarse
    -- class, detailed_purpose the free-text refinement.
    users             TEXT,
    purpose           TEXT,
    detailed_purpose  TEXT,

    -- The two axes that do not exist anywhere else in this schema.
    launch_mass_kg    REAL CHECK (launch_mass_kg IS NULL OR launch_mass_kg > 0),
    dry_mass_kg       REAL CHECK (dry_mass_kg    IS NULL OR dry_mass_kg    > 0),
    power_watts       REAL CHECK (power_watts    IS NULL OR power_watts    > 0),
    expected_lifetime_yr REAL CHECK (expected_lifetime_yr IS NULL
                                     OR expected_lifetime_yr > 0),

    launch_date       DATE,
    launch_site       TEXT,
    launch_vehicle    TEXT,
    orbit_class       TEXT,
    orbit_type        TEXT,

    -- ── Provenance. The whole reason this is a separate table. ──────
    --
    -- `as_of_date` is what the data is ABOUT, and it is NOT NULL on
    -- purpose: a UCS row without its vintage is a 2023 number that will
    -- be read as current by the next person to plot it.
    data_source       TEXT NOT NULL DEFAULT 'ucs',
    as_of_date        DATE NOT NULL,
    -- Which downloaded file this came from. The source is paused, so if
    -- it ever resumes there will be two snapshots and this is how a
    -- reader tells which one they are looking at.
    source_file       TEXT,

    created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    last_seen_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- The quadrant's two axes, and the tag it groups by.
CREATE INDEX IF NOT EXISTS idx_specs_mass_power
    ON satellite_specs (launch_mass_kg, power_watts);
CREATE INDEX IF NOT EXISTS idx_specs_contractor
    ON satellite_specs (contractor);

-- ── RLS and grants, BOTH layers ──────────────────────────────────────
--
-- 022 is the standing lesson: a policy without a grant is inert and a
-- grant without a policy returns zero rows, and both failures are quiet
-- until someone reads the data. 023 was the same bug one layer along.
-- Neither half is optional and they are written together here.

ALTER TABLE satellite_specs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read satellite_specs" ON satellite_specs;
CREATE POLICY "Public read satellite_specs"
    ON satellite_specs FOR SELECT USING (true);

DROP POLICY IF EXISTS "pipeline writes satellite_specs" ON satellite_specs;
CREATE POLICY "pipeline writes satellite_specs"
    ON satellite_specs FOR ALL TO pipeline USING (true) WITH CHECK (true);

GRANT SELECT ON satellite_specs TO anon;
GRANT SELECT, INSERT, UPDATE ON satellite_specs TO pipeline;
