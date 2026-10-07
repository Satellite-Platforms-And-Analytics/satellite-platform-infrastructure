-- ============================================================
-- 022_cost_claims_public_read.sql — make 021's policy do what it says
--
-- 021 created:
--     CREATE POLICY "Public read cost_claims"
--         ON cost_claims FOR SELECT USING (true);
-- and then granted SELECT only to `pipeline`.
--
-- That policy was inert. RLS and GRANT are two independent layers: a
-- policy decides WHICH ROWS a role may see, a grant decides whether
-- the role may touch the table at all. With the grant missing, anon got
-- "permission denied for table cost_claims" and never reached the
-- policy — the exact mirror of AD-088, where a GRANT without a policy
-- left UPDATEs matching zero rows. Same two layers, opposite half
-- missing, and both failures are quiet until someone reads the data.
--
-- Found on 2026-10-07 by reading apply_migration.py's grant dump after
-- applying 021: cost_claims was absent from the 25 tables anon can
-- read, while every other public table was present. The listing was
-- printed for a different reason and answered this question by
-- accident, which is an argument for printing it.
--
-- Decision: grant public read, matching the other 25. 021's own comment
-- calls cost_claim_conflicts "a product surface here, not a debugging
-- aid" — disagreement between sources is meant to be visible to the
-- frontend, not just to the pipeline.
-- ============================================================

-- 021 first, or there is nothing to grant on.
DO $$
BEGIN
    IF to_regclass('public.cost_claims') IS NULL THEN
        RAISE EXCEPTION
            'cost_claims does not exist — apply 021_cost_claims.sql first. Nothing in 022 has been applied.';
    END IF;
END $$;

-- The TABLE grant is what the views need too, not a separate concern.
-- Both views carry security_invoker = true (AD-070), so they execute
-- with the CALLER's privileges: granting SELECT on a view alone would
-- still fail at the base table. Three grants, one requirement.
GRANT SELECT ON cost_claims           TO anon, authenticated;
GRANT SELECT ON cost_claims_resolved  TO anon, authenticated;
GRANT SELECT ON cost_claim_conflicts  TO anon, authenticated;

-- Writes stay where 021 put them. This migration widens reading only;
-- nothing here grants INSERT, UPDATE, DELETE or TRUNCATE to anyone, and
-- "pipeline writes cost_claims" remains the only write policy.
