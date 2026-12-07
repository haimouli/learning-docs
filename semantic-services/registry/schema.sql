-- Semantic Services registry: system of record for data products and their approved contracts.
-- PostgreSQL 15+. Written by the control plane only. The query service never connects to this database.
-- Content that Ossie validates is stored as text (exact bytes, comments kept) plus parsed jsonb (queries).

CREATE SCHEMA IF NOT EXISTS registry;
SET search_path = registry, public;

-- ---------------------------------------------------------------- types

CREATE TYPE org_kind AS ENUM ('BANK', 'LOB', 'SUB_LOB', 'DOMAIN');
CREATE TYPE product_status AS ENUM ('ACTIVE', 'DEPRECATED', 'RETIRED');
CREATE TYPE artifact_kind AS ENUM (
  'PRODUCT_DEFINITION', 'SEMANTIC_MODEL', 'ONTOLOGY_FRAGMENT', 'MAPPING', 'OVERLAY',
  'BINDINGS', 'SHAPES', 'EDGE', 'OPERATIONS', 'TEST_FIXTURE');
CREATE TYPE version_status AS ENUM ('APPROVED', 'PUBLISHED', 'SUPERSEDED', 'RETIRED');
CREATE TYPE change_state AS ENUM (
  'DRAFT', 'IN_PROGRESS', 'SUBMITTED', 'APPROVAL_PENDING', 'CHANGES_REQUESTED',
  'APPROVED', 'PUBLISHED', 'REJECTED', 'CANCELLED', 'SUPERSEDED');
CREATE TYPE change_op AS ENUM ('CREATE', 'UPDATE', 'DELETE');
CREATE TYPE registry_role AS ENUM (
  'AUTHOR', 'DATA_OWNER', 'DOMAIN_OWNER', 'ONTOLOGY_STEWARD', 'SECURITY_APPROVER', 'RELEASE_MANAGER', 'PLATFORM_ADMIN');
CREATE TYPE approver_resolver AS ENUM ('SAME_PRODUCT', 'EDGE_TARGET_PRODUCT', 'DOMAIN', 'ENTERPRISE');
CREATE TYPE requirement_status AS ENUM ('PENDING', 'SATISFIED', 'REJECTED', 'VOID');
CREATE TYPE decision_kind AS ENUM ('APPROVED', 'REJECTED', 'CHANGES_REQUESTED');
CREATE TYPE gate_status AS ENUM ('QUEUED', 'RUNNING', 'PASSED', 'FAILED', 'ERROR');
CREATE TYPE release_status AS ENUM ('BUILDING', 'STAGED', 'VERIFIED', 'ACTIVE', 'SUPERSEDED', 'FAILED', 'ROLLED_BACK');

-- ---------------------------------------------------------------- hierarchy and products

CREATE TABLE org_unit (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  stable_id   text NOT NULL UNIQUE,                 -- e.g. lob_cb. Never changes, even if the slug does
  kind        org_kind NOT NULL,
  parent_id   uuid REFERENCES org_unit (id),
  slug        text NOT NULL,                        -- readable path segment, can change in a reorganization
  name        text NOT NULL,
  datahub_urn text,
  retired_at  timestamptz,
  CONSTRAINT org_parent_rule CHECK ((kind = 'BANK') = (parent_id IS NULL)),
  UNIQUE (id, kind)
);

CREATE TABLE data_product (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  stable_id         text NOT NULL UNIQUE,           -- e.g. dp_posted_transactions
  domain_id         uuid NOT NULL,
  domain_kind       org_kind NOT NULL DEFAULT 'DOMAIN' CHECK (domain_kind = 'DOMAIN'),
  slug              text NOT NULL,
  name              text NOT NULL,
  status            product_status NOT NULL DEFAULT 'ACTIVE',
  enterprise_shared boolean NOT NULL DEFAULT false, -- shared concepts need steward approval
  datahub_urn       text,
  created_by        text NOT NULL,
  created_at        timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (domain_id, domain_kind) REFERENCES org_unit (id, kind),
  UNIQUE (domain_id, slug)
);

-- Who may do what. Group names come from the enterprise identity provider.
CREATE TABLE role_assignment (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  group_name  text NOT NULL,
  role        registry_role NOT NULL,
  product_id  uuid REFERENCES data_product (id),
  org_unit_id uuid REFERENCES org_unit (id),
  CONSTRAINT one_scope CHECK (NOT (product_id IS NOT NULL AND org_unit_id IS NOT NULL)),  -- both null = enterprise scope
  UNIQUE NULLS NOT DISTINCT (group_name, role, product_id, org_unit_id)
);

-- ---------------------------------------------------------------- artifacts and immutable versions

CREATE TABLE artifact (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kind       artifact_kind NOT NULL,
  product_id uuid REFERENCES data_product (id),     -- null for enterprise-level artifacts
  name       text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX artifact_identity ON artifact (kind, COALESCE(product_id, '00000000-0000-0000-0000-000000000000'::uuid), name);

CREATE TABLE artifact_version (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  artifact_id      uuid NOT NULL REFERENCES artifact (id),
  version          integer NOT NULL CHECK (version > 0),
  content_text     text NOT NULL,
  content          jsonb NOT NULL,
  digest           text NOT NULL CHECK (digest ~ '^sha256:[0-9a-f]{64}$'),
  is_deleted       boolean NOT NULL DEFAULT false,   -- a DELETE change registers a tombstone version
  status           version_status NOT NULL DEFAULT 'APPROVED',
  registered_from  uuid,                             -- change_revision that produced it (FK added below)
  registered_at    timestamptz NOT NULL DEFAULT now(),
  published_at     timestamptz,                      -- first time it went live in production. Kept if the release is rolled back
  inactive_at      timestamptz,                      -- when it stopped being live (superseded or retired)
  superseded_by    uuid REFERENCES artifact_version (id),
  UNIQUE (artifact_id, version),
  CONSTRAINT inactive_has_date CHECK ((status IN ('SUPERSEDED', 'RETIRED')) = (inactive_at IS NOT NULL)),
  CONSTRAINT published_has_date CHECK (status <> 'PUBLISHED' OR published_at IS NOT NULL)
);

CREATE FUNCTION frozen_row() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN RAISE EXCEPTION '% rows are frozen', TG_TABLE_NAME USING ERRCODE = 'integrity_constraint_violation'; END $$;

-- Content is immutable. Only the lifecycle status may change.
CREATE FUNCTION artifact_version_immutable() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.artifact_id <> OLD.artifact_id OR NEW.version <> OLD.version OR NEW.content_text <> OLD.content_text
     OR NEW.content <> OLD.content OR NEW.digest <> OLD.digest OR NEW.is_deleted <> OLD.is_deleted THEN
    RAISE EXCEPTION 'artifact_version % is immutable', OLD.id USING ERRCODE = 'integrity_constraint_violation';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER artifact_version_immutable BEFORE UPDATE ON artifact_version
  FOR EACH ROW EXECUTE FUNCTION artifact_version_immutable();
CREATE TRIGGER artifact_version_no_delete BEFORE DELETE ON artifact_version FOR EACH ROW EXECUTE FUNCTION frozen_row();

-- Dependency index, filled when a version is registered. Answers "who depends on this?" for incremental validation.
CREATE TABLE artifact_dependency (
  from_version_id uuid NOT NULL REFERENCES artifact_version (id),
  to_artifact_id  uuid NOT NULL REFERENCES artifact (id),
  kind            text NOT NULL CHECK (kind IN ('EDGE', 'ONTOLOGY_REF', 'MODEL_REF', 'BINDING', 'OTHER')),
  PRIMARY KEY (from_version_id, to_artifact_id, kind)
);

-- ---------------------------------------------------------------- changes and workflow

CREATE TABLE change_request (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  change_no        bigint GENERATED ALWAYS AS IDENTITY UNIQUE,
  key              text GENERATED ALWAYS AS ('CHG-' || change_no::text) STORED,
  product_id       uuid REFERENCES data_product (id), -- null for an enterprise-level change
  title            text NOT NULL,
  description      text,
  state            change_state NOT NULL DEFAULT 'DRAFT',
  created_by       text NOT NULL,
  owner_group      text NOT NULL,
  current_revision_id uuid,
  cancel_reason    text,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  row_version      integer NOT NULL DEFAULT 1
);
CREATE INDEX change_request_state ON change_request (state, product_id);

-- Working copy. Editable only while the change is DRAFT, IN_PROGRESS, or CHANGES_REQUESTED.
CREATE TABLE change_item (
  change_id       uuid NOT NULL REFERENCES change_request (id),
  artifact_id     uuid NOT NULL REFERENCES artifact (id),
  op              change_op NOT NULL,
  base_version_id uuid REFERENCES artifact_version (id),  -- the version this edit started from. Null for CREATE
  content_text    text,
  content         jsonb,
  content_digest  text,
  updated_at      timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (change_id, artifact_id),
  CONSTRAINT content_required CHECK (op = 'DELETE' OR (content_text IS NOT NULL AND content IS NOT NULL AND content_digest IS NOT NULL))
);

-- A frozen snapshot, created on every submit. Approvals bind to a revision, never to the working copy.
CREATE TABLE change_revision (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  change_id    uuid NOT NULL REFERENCES change_request (id),
  revision_no  integer NOT NULL CHECK (revision_no > 0),
  digest       text NOT NULL CHECK (digest ~ '^sha256:[0-9a-f]{64}$'),
  submitted_by text NOT NULL,
  submitted_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (change_id, revision_no)
);
ALTER TABLE change_request ADD FOREIGN KEY (current_revision_id) REFERENCES change_revision (id);
ALTER TABLE artifact_version ADD FOREIGN KEY (registered_from) REFERENCES change_revision (id);

CREATE TABLE change_revision_item (
  revision_id     uuid NOT NULL REFERENCES change_revision (id),
  artifact_id     uuid NOT NULL REFERENCES artifact (id),
  op              change_op NOT NULL,
  base_version_id uuid REFERENCES artifact_version (id),
  content_text    text,
  content         jsonb,
  content_digest  text,
  PRIMARY KEY (revision_id, artifact_id)
);

CREATE TRIGGER revision_frozen BEFORE UPDATE OR DELETE ON change_revision FOR EACH ROW EXECUTE FUNCTION frozen_row();
CREATE TRIGGER revision_item_frozen BEFORE UPDATE OR DELETE ON change_revision_item FOR EACH ROW EXECUTE FUNCTION frozen_row();

-- Validation gates (Ossie and platform gates). revision_id is null for a dry run on the working copy.
CREATE TABLE validation_run (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  change_id     uuid NOT NULL REFERENCES change_request (id),
  revision_id   uuid REFERENCES change_revision (id),
  gate          text NOT NULL,                       -- e.g. ossie.schema, ossie.portability, platform.edges, platform.bindings
  status        gate_status NOT NULL DEFAULT 'QUEUED',
  tool_versions jsonb NOT NULL DEFAULT '{}',          -- Ossie spec, validator, SDK, platform build
  report        jsonb,
  queued_at     timestamptz NOT NULL DEFAULT now(),
  started_at    timestamptz,
  finished_at   timestamptz
);
CREATE INDEX validation_run_queue ON validation_run (status, queued_at) WHERE status = 'QUEUED';  -- workers poll with FOR UPDATE SKIP LOCKED
CREATE UNIQUE INDEX validation_run_revision_gate ON validation_run (revision_id, gate) WHERE revision_id IS NOT NULL;

-- ---------------------------------------------------------------- approvals

-- Rules decide who must approve. The service evaluates them on submit and writes the requirements.
CREATE TABLE approval_rule (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name           text NOT NULL UNIQUE,
  artifact_kinds artifact_kind[],                    -- null = any kind
  only_enterprise_shared boolean NOT NULL DEFAULT false,
  conditions     jsonb NOT NULL DEFAULT '{}',         -- e.g. {"classification_in": ["pii"]}
  required_role  registry_role NOT NULL,
  resolver       approver_resolver NOT NULL,
  min_approvals  integer NOT NULL DEFAULT 1 CHECK (min_approvals > 0),
  active         boolean NOT NULL DEFAULT true
);

CREATE TABLE approval_requirement (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  change_id         uuid NOT NULL REFERENCES change_request (id),
  revision_id       uuid NOT NULL REFERENCES change_revision (id),
  rule_id           uuid REFERENCES approval_rule (id),
  required_role     registry_role NOT NULL,
  scope_product_id  uuid REFERENCES data_product (id),
  scope_org_unit_id uuid REFERENCES org_unit (id),
  min_approvals     integer NOT NULL DEFAULT 1 CHECK (min_approvals > 0),
  status            requirement_status NOT NULL DEFAULT 'PENDING',
  reason            text NOT NULL,                    -- why this approval is needed, shown to the approver
  created_at        timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX approval_requirement_open ON approval_requirement (change_id, status);

CREATE TABLE approval_decision (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  requirement_id uuid NOT NULL REFERENCES approval_requirement (id),
  revision_id    uuid NOT NULL REFERENCES change_revision (id),
  decided_by     text NOT NULL,
  decision       decision_kind NOT NULL,
  comment        text,
  decided_at     timestamptz NOT NULL DEFAULT now(),
  UNIQUE (requirement_id, decided_by)
);

-- Separation of duties: nobody approves a revision they submitted, and a decision applies only to its own revision.
CREATE FUNCTION approval_decision_guard() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE submitter text; req_revision uuid;
BEGIN
  SELECT submitted_by INTO submitter FROM change_revision WHERE id = NEW.revision_id;
  SELECT revision_id INTO req_revision FROM approval_requirement WHERE id = NEW.requirement_id;
  IF req_revision <> NEW.revision_id THEN
    RAISE EXCEPTION 'decision revision does not match the requirement revision' USING ERRCODE = 'check_violation';
  END IF;
  IF submitter = NEW.decided_by THEN
    RAISE EXCEPTION 'the submitter cannot decide on their own revision' USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER approval_decision_guard BEFORE INSERT ON approval_decision FOR EACH ROW EXECUTE FUNCTION approval_decision_guard();
CREATE TRIGGER approval_decision_frozen BEFORE UPDATE OR DELETE ON approval_decision FOR EACH ROW EXECUTE FUNCTION frozen_row();

-- ---------------------------------------------------------------- audit

CREATE TABLE audit_event (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  at         timestamptz NOT NULL DEFAULT now(),
  actor      text NOT NULL,
  action     text NOT NULL,
  entity     text NOT NULL,
  entity_id  uuid,
  change_id  uuid,
  from_state text,
  to_state   text,
  detail     jsonb NOT NULL DEFAULT '{}'
);
CREATE INDEX audit_event_change ON audit_event (change_id, id);
CREATE TRIGGER audit_event_append_only BEFORE UPDATE OR DELETE ON audit_event FOR EACH ROW EXECUTE FUNCTION frozen_row();

-- ---------------------------------------------------------------- state machine

CREATE TABLE change_transition (
  from_state change_state NOT NULL,
  to_state   change_state NOT NULL,
  PRIMARY KEY (from_state, to_state)
);
INSERT INTO change_transition VALUES
  ('DRAFT', 'IN_PROGRESS'), ('DRAFT', 'CANCELLED'),
  ('IN_PROGRESS', 'SUBMITTED'), ('IN_PROGRESS', 'CANCELLED'),
  ('SUBMITTED', 'APPROVAL_PENDING'), ('SUBMITTED', 'IN_PROGRESS'), ('SUBMITTED', 'CANCELLED'),
  ('APPROVAL_PENDING', 'APPROVED'), ('APPROVAL_PENDING', 'REJECTED'), ('APPROVAL_PENDING', 'CHANGES_REQUESTED'),
  ('APPROVAL_PENDING', 'IN_PROGRESS'), ('APPROVAL_PENDING', 'CANCELLED'),
  ('CHANGES_REQUESTED', 'IN_PROGRESS'), ('CHANGES_REQUESTED', 'SUBMITTED'), ('CHANGES_REQUESTED', 'CANCELLED'),
  ('APPROVED', 'PUBLISHED'), ('APPROVED', 'SUPERSEDED'), ('APPROVED', 'CANCELLED');
-- PUBLISHED, REJECTED, CANCELLED, and SUPERSEDED have no outgoing transitions, so they are terminal.

CREATE FUNCTION change_request_guard() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.state <> OLD.state THEN
    IF NOT EXISTS (SELECT 1 FROM change_transition WHERE from_state = OLD.state AND to_state = NEW.state) THEN
      RAISE EXCEPTION 'illegal change transition % -> %', OLD.state, NEW.state USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.state = 'CANCELLED' AND COALESCE(NEW.cancel_reason, '') = '' THEN
      RAISE EXCEPTION 'a cancel reason is required' USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.state IN ('SUBMITTED', 'APPROVAL_PENDING', 'APPROVED') AND NEW.current_revision_id IS NULL THEN
      RAISE EXCEPTION 'state % requires a submitted revision', NEW.state USING ERRCODE = 'check_violation';
    END IF;
    INSERT INTO audit_event (actor, action, entity, entity_id, change_id, from_state, to_state)
    VALUES (COALESCE(current_setting('registry.actor', true), 'unknown'), 'CHANGE_TRANSITION', 'change_request', NEW.id, NEW.id, OLD.state::text, NEW.state::text);
  ELSIF OLD.state IN ('PUBLISHED', 'REJECTED', 'CANCELLED', 'SUPERSEDED') THEN
    RAISE EXCEPTION 'change % is in terminal state %', OLD.id, OLD.state USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.row_version <> OLD.row_version + 1 THEN
    RAISE EXCEPTION 'stale update: row_version must advance by one' USING ERRCODE = 'serialization_failure';
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END $$;
CREATE TRIGGER change_request_guard BEFORE UPDATE ON change_request FOR EACH ROW EXECUTE FUNCTION change_request_guard();

-- The working copy is editable only in authoring states.
CREATE FUNCTION change_item_guard() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE s change_state; cid uuid;
BEGIN
  cid := CASE WHEN TG_OP = 'DELETE' THEN OLD.change_id ELSE NEW.change_id END;
  SELECT state INTO s FROM change_request WHERE id = cid;
  IF s NOT IN ('DRAFT', 'IN_PROGRESS', 'CHANGES_REQUESTED') THEN
    RAISE EXCEPTION 'change items are locked in state %', s USING ERRCODE = 'check_violation';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
CREATE TRIGGER change_item_guard BEFORE INSERT OR UPDATE OR DELETE ON change_item FOR EACH ROW EXECUTE FUNCTION change_item_guard();

-- ---------------------------------------------------------------- releases and activation

CREATE TABLE release (
  id                       uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  env                      text NOT NULL CHECK (env IN ('dev', 'test', 'prod')),
  release_no               bigint GENERATED ALWAYS AS IDENTITY UNIQUE,
  status                   release_status NOT NULL DEFAULT 'BUILDING',
  datahub_snapshot_digest  text,
  ossie_spec_version       text,
  validator_version        text,
  bundle_uri               text,
  bundle_digest            text,
  created_by               text NOT NULL,
  created_at               timestamptz NOT NULL DEFAULT now(),
  activated_at             timestamptz,
  deactivated_at           timestamptz                -- when another release replaced it
);

CREATE TABLE release_item (
  release_id          uuid NOT NULL REFERENCES release (id),
  artifact_version_id uuid NOT NULL REFERENCES artifact_version (id),
  PRIMARY KEY (release_id, artifact_version_id)
);

-- Production releases need a release manager decision, recorded separately from content approvals.
CREATE TABLE release_approval (
  release_id uuid NOT NULL REFERENCES release (id),
  approver   text NOT NULL,
  decision   decision_kind NOT NULL,
  comment    text,
  decided_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (release_id, approver)
);

-- One row per environment. The active pointer changes only through activate_release (compare-and-set).
CREATE TABLE environment (
  env               text PRIMARY KEY CHECK (env IN ('dev', 'test', 'prod')),
  active_release_id uuid REFERENCES release (id),
  row_version       integer NOT NULL DEFAULT 1
);
INSERT INTO environment (env) VALUES ('dev'), ('test'), ('prod');

CREATE FUNCTION activate_release(p_env text, p_release uuid, p_expected_version integer, p_actor text)
RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE r release%ROWTYPE; prev uuid; n integer;
BEGIN
  SELECT * INTO r FROM release WHERE id = p_release FOR UPDATE;
  IF r.id IS NULL OR r.env <> p_env THEN RAISE EXCEPTION 'release % does not belong to %', p_release, p_env; END IF;
  IF r.status NOT IN ('VERIFIED', 'SUPERSEDED') THEN        -- SUPERSEDED means a retained earlier release, so this is a rollback
    RAISE EXCEPTION 'release % is % and must be VERIFIED or a retained SUPERSEDED release', p_release, r.status;
  END IF;
  IF p_env = 'prod' AND NOT EXISTS (SELECT 1 FROM release_approval WHERE release_id = p_release AND decision = 'APPROVED') THEN
    RAISE EXCEPTION 'a production release needs a release approval';
  END IF;

  SELECT active_release_id INTO prev FROM environment WHERE env = p_env;
  UPDATE environment SET active_release_id = p_release, row_version = row_version + 1
   WHERE env = p_env AND row_version = p_expected_version;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 THEN RETURN false; END IF;                -- another activation won

  UPDATE release SET status = 'SUPERSEDED', deactivated_at = now() WHERE id = prev;
  UPDATE release SET status = 'ACTIVE', activated_at = now(), deactivated_at = NULL WHERE id = p_release;

  IF p_env = 'prod' THEN
    -- Anything live that this release does not contain becomes inactive, dated now, and points at its replacement if there is one.
    UPDATE artifact_version av
       SET status = 'SUPERSEDED', inactive_at = now(),
           superseded_by = (SELECT nv.id FROM release_item ri JOIN artifact_version nv ON nv.id = ri.artifact_version_id
                             WHERE ri.release_id = p_release AND nv.artifact_id = av.artifact_id LIMIT 1)
     WHERE av.status = 'PUBLISHED'
       AND av.id NOT IN (SELECT artifact_version_id FROM release_item WHERE release_id = p_release);
    -- What the release contains is live. published_at keeps the first time it went live.
    UPDATE artifact_version
       SET status = 'PUBLISHED', published_at = COALESCE(published_at, now()), inactive_at = NULL, superseded_by = NULL
     WHERE id IN (SELECT artifact_version_id FROM release_item WHERE release_id = p_release);
    PERFORM set_config('registry.actor', p_actor, true);
    UPDATE change_request cr SET state = 'PUBLISHED', row_version = cr.row_version + 1
     WHERE cr.state = 'APPROVED'
       AND cr.current_revision_id IN (SELECT registered_from FROM artifact_version av
                                       JOIN release_item ri ON ri.artifact_version_id = av.id WHERE ri.release_id = p_release);
  END IF;
  RETURN true;
END $$;

-- ---------------------------------------------------------------- views

-- Latest approved or published version of each artifact, ignoring tombstones. The baseline for a new edit.
CREATE VIEW current_artifact AS
SELECT DISTINCT ON (a.id) a.id AS artifact_id, a.kind, a.product_id, a.name, v.id AS version_id, v.version, v.digest, v.status
  FROM artifact a JOIN artifact_version v ON v.artifact_id = a.id
 WHERE v.status IN ('APPROVED', 'PUBLISHED') AND NOT v.is_deleted
 ORDER BY a.id, v.version DESC;

-- What is live in production right now.
CREATE VIEW live_artifact AS
SELECT a.id AS artifact_id, a.kind, a.product_id, a.name, v.id AS version_id, v.version, v.digest, v.published_at
  FROM artifact a JOIN artifact_version v ON v.artifact_id = a.id
 WHERE v.status = 'PUBLISHED' AND NOT v.is_deleted;

-- Worklist: changes with open approval requirements.
CREATE VIEW pending_approvals AS
SELECT cr.key, cr.title, cr.product_id, ar.id AS requirement_id, ar.required_role, ar.scope_product_id, ar.reason,
       ar.min_approvals, count(d.id) FILTER (WHERE d.decision = 'APPROVED') AS approvals
  FROM change_request cr
  JOIN approval_requirement ar ON ar.change_id = cr.id AND ar.revision_id = cr.current_revision_id AND ar.status = 'PENDING'
  LEFT JOIN approval_decision d ON d.requirement_id = ar.id
 WHERE cr.state = 'APPROVAL_PENDING'
 GROUP BY cr.key, cr.title, cr.product_id, ar.id;
