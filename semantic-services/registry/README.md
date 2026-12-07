# Registry: Postgres data model and workflow

The control plane keeps data products and their contracts in PostgreSQL. A data owner creates a product, authors its contracts (semantic model, ontology fragment, shapes, overlay, bindings, edges, operations), validates them, submits them for approval, and publishes through a release.

* [schema.sql](schema.sql) is the schema, written for PostgreSQL 15 or later.
* [test_schema.py](test_schema.py) runs it on a real embedded Postgres and checks the workflow and its guards (49 checks, all passing).

This covers the database. The service code that evaluates approval rules, runs validation, registers versions, and builds releases is not written. Those steps are described below as the intended behavior.

## What lives here and what does not

| In Postgres (system of record) | Not in Postgres |
| ----- | ----- |
| Org hierarchy and data products, with stable IDs | Physical datasets, columns, types, lineage: DataHub. Bindings in Postgres point to physical URNs |
| Immutable, digest-addressed versions of every contract | Release bundles and the active manifest the query service loads: S3 |
| Changes, revisions, validation runs, approvals, release records | Derived stores: Neptune, OpenSearch, ElastiCache |
| Role assignments and approval rules | Business data: lake and Snowflake |
| An append-only audit log | |

The query service never connects to this database. It loads a release bundle from S3.

## Change lifecycle

A change is the unit of authoring, validation, and approval. It belongs to one product (or to the enterprise for shared concepts) and holds a working copy of the artifacts it creates, updates, or deletes.

```mermaid
stateDiagram-v2
    [*] --> DRAFT
    DRAFT --> IN_PROGRESS: first edit saved
    DRAFT --> CANCELLED
    IN_PROGRESS --> SUBMITTED: submit (freezes a revision)
    IN_PROGRESS --> CANCELLED
    SUBMITTED --> APPROVAL_PENDING: gates passed, approvers assigned
    SUBMITTED --> IN_PROGRESS: gates failed or withdrawn
    SUBMITTED --> CANCELLED
    APPROVAL_PENDING --> APPROVED: all requirements satisfied
    APPROVAL_PENDING --> REJECTED
    APPROVAL_PENDING --> CHANGES_REQUESTED
    APPROVAL_PENDING --> IN_PROGRESS: withdrawn
    APPROVAL_PENDING --> CANCELLED
    CHANGES_REQUESTED --> IN_PROGRESS: author edits
    CHANGES_REQUESTED --> SUBMITTED: resubmit
    CHANGES_REQUESTED --> CANCELLED
    APPROVED --> PUBLISHED: included in an active production release
    APPROVED --> SUPERSEDED: newer approved change on the same artifact
    APPROVED --> CANCELLED: before it enters a release
    PUBLISHED --> [*]
    REJECTED --> [*]
    CANCELLED --> [*]
    SUPERSEDED --> [*]
```

| State | Meaning | Editable | Who moves it on |
| ----- | ----- | ----- | ----- |
| `DRAFT` | Created, little or no content yet | Yes | Author |
| `IN_PROGRESS` | Being authored. Dry-run validation allowed at any time | Yes | Author |
| `SUBMITTED` | Revision frozen. Automatic gates running | No | System |
| `APPROVAL_PENDING` | Gates passed. Approval requirements are open | No | Approvers |
| `CHANGES_REQUESTED` | An approver sent it back with comments | Yes | Author |
| `APPROVED` | All requirements satisfied. Versions are registered and immutable | No | Release manager (through a release) |
| `PUBLISHED` | Active in a production release | No | System, when the release activates |
| `REJECTED` | An approver rejected it. Terminal | No | |
| `CANCELLED` | Withdrawn by the author or an admin, with a required reason. Terminal | No | |
| `SUPERSEDED` | Approved but overtaken by a newer approved change on the same artifact. Terminal | No | System |

The database enforces these rules, so no service bug or direct SQL session can skip a step:

* Transitions follow the `change_transition` table. Terminal states cannot change.
* `SUBMITTED`, `APPROVAL_PENDING`, and `APPROVED` need a submitted revision.
* Cancelling needs a reason.
* The working copy (`change_item`) can be edited only in `DRAFT`, `IN_PROGRESS`, and `CHANGES_REQUESTED`.
* Every update must advance `row_version` by one, so two concurrent writers cannot both win.
* Every transition writes an audit event with the actor.

### Revisions and approvals

* Each submit freezes a **revision**: a digest and a copy of every item. Revisions cannot be changed or deleted.
* Approvals bind to a revision. If the author edits and resubmits, the new revision gets new requirements and the earlier approvals do not carry over.
* **Separation of duties** is enforced in the database: the submitter cannot decide on their own revision, and a decision must match its requirement's revision. Decisions cannot be altered. If an owner submits a change, a different member of the owning group, or a domain owner, must approve. Every product therefore needs at least two people able to approve it.

## Who approves what

Approval rules are data. On submit, the service evaluates them against the revision and writes `approval_requirement` rows, each with a human-readable reason. Starting rules (proposed):

| Rule | Applies to | Approver role | Resolver |
| ----- | ----- | ----- | ----- |
| Product owner approval | Any artifact of a product | `DATA_OWNER` | `SAME_PRODUCT` |
| New product | `PRODUCT_DEFINITION` create | `DOMAIN_OWNER` | `DOMAIN` |
| Shared concept | Ontology fragment of an enterprise-shared product | `ONTOLOGY_STEWARD` | `ENTERPRISE` |
| Cross-domain edge | `EDGE` | `DATA_OWNER` of the target product | `EDGE_TARGET_PRODUCT` |
| Access policy or PII exposure | `OVERLAY` changing policy, masking, or classification (a `conditions` filter) | `SECURITY_APPROVER` | `ENTERPRISE` |
| Production release | A release | `RELEASE_MANAGER` | Recorded in `release_approval` |

Group names are mapped to roles in `role_assignment`, scoped to the whole enterprise, an org unit, or one product. The groups come from the enterprise identity provider.

## Data model

```mermaid
erDiagram
    ORG_UNIT ||--o{ ORG_UNIT : "parent of"
    ORG_UNIT ||--o{ DATA_PRODUCT : contains
    DATA_PRODUCT ||--o{ ARTIFACT : owns
    ARTIFACT ||--o{ ARTIFACT_VERSION : "has immutable"
    DATA_PRODUCT ||--o{ CHANGE_REQUEST : "is changed by"
    CHANGE_REQUEST ||--o{ CHANGE_ITEM : "working copy"
    CHANGE_REQUEST ||--o{ CHANGE_REVISION : "frozen on submit"
    CHANGE_REVISION ||--o{ CHANGE_REVISION_ITEM : snapshots
    CHANGE_REVISION ||--o{ VALIDATION_RUN : "gates"
    CHANGE_REVISION ||--o{ APPROVAL_REQUIREMENT : requires
    APPROVAL_REQUIREMENT ||--o{ APPROVAL_DECISION : "decided by"
    CHANGE_REVISION ||--o{ ARTIFACT_VERSION : registers
    RELEASE ||--o{ RELEASE_ITEM : includes
    ARTIFACT_VERSION ||--o{ RELEASE_ITEM : "included in"
    ENVIRONMENT ||--o| RELEASE : "active"
    ARTIFACT_VERSION ||--o{ ARTIFACT_DEPENDENCY : "depends on"
```

| Table | Purpose |
| ----- | ----- |
| `org_unit` | Bank, LoB, Sub-LoB, and Domain, each with a stable ID and a changeable slug |
| `data_product` | A product under a domain. A database constraint requires the parent to be a `DOMAIN` |
| `role_assignment` | Group to role, scoped to enterprise, org unit, or product |
| `artifact` | A named contract of a kind (`SEMANTIC_MODEL`, `ONTOLOGY_FRAGMENT`, `MAPPING`, `OVERLAY`, `BINDINGS`, `SHAPES`, `EDGE`, `OPERATIONS`, `PRODUCT_DEFINITION`, `TEST_FIXTURE`) |
| `artifact_version` | Immutable content, as exact text plus parsed `jsonb`, with a SHA-256 digest. Only the lifecycle fields change: `status` (`APPROVED`, `PUBLISHED`, `SUPERSEDED`, `RETIRED`), `published_at`, `inactive_at`, and `superseded_by`. A database constraint requires an inactive date on every superseded or retired version. A delete registers a tombstone |
| `artifact_dependency` | Filled at registration. Answers "which artifacts depend on this?" so validation can be incremental |
| `change_request`, `change_item` | The change and its editable working copy |
| `change_revision`, `change_revision_item` | Frozen snapshots taken on submit |
| `validation_run` | One result per revision and gate, with tool versions and a report. Workers poll queued rows with `FOR UPDATE SKIP LOCKED`. A null revision is a dry run on the working copy |
| `approval_rule`, `approval_requirement`, `approval_decision` | Who must approve, what is open, and what was decided |
| `release`, `release_item`, `release_approval`, `environment` | Releases per environment, their contents, the production approval, and the one active pointer per environment |
| `audit_event` | Append-only record of every transition, with actor |

Views: `current_artifact` (latest approved or published version of each artifact, which is the baseline for the next edit), `live_artifact` (what is live in production now), and `pending_approvals` (the approver worklist).

## Editing something that is already published

A published version is never edited. An owner edits by starting a new change, and the old version stays live until the new one is released.

| Step | What happens | Version v1 | Version v2 |
| ----- | ----- | ----- | ----- |
| 1. Edit | The owner opens the current version. The working copy is pre-filled from it, with `base_version_id` pointing at v1, and the diff against v1 is shown | `PUBLISHED`, still live | does not exist |
| 2. Submit and approve | Same gates and approvals as any change, bound to the frozen revision | `PUBLISHED` | does not exist |
| 3. Register | On approval, v2 is registered as a new immutable version | `PUBLISHED` | `APPROVED`. Approved, but not live |
| 4. Release | A release containing v2 is built, staged, verified, and approved | `PUBLISHED` | `APPROVED` |
| 5. Activate | `activate_release` swaps the production pointer | `SUPERSEDED`, with `inactive_at` set to the activation time and `superseded_by` pointing at v2 | `PUBLISHED`, with `published_at` set |

Rules:

* **v1 goes inactive on activation, not on approval.** Until the release activates, v1 is what customers are served, so marking it inactive earlier would leave nothing live. The inactive date is the activation time of the release that replaced it.
* **Only production activation changes version status.** Dev and test activations are recorded in the release history (`release_item`, `activated_at`, `deactivated_at`). The status on a version describes production.
* **A release is a full snapshot.** Anything live that the new release does not contain also becomes `SUPERSEDED`, dated, with no replacement. Anything the release contains is live.
* **Unchanged artifacts stay live.** Only the edited artifact gets a new version. The others keep their version and their `published_at`.
* **Rollback** re-activates a retained earlier release. Its versions become `PUBLISHED` again, `inactive_at` and `superseded_by` are cleared, and `published_at` keeps the first time the version went live. The versions that were rolled back become `SUPERSEDED` with a new inactive date. The change that created them stays `PUBLISHED`: a change records an approval, and the release history records what was live and when.
* **Two edits on the same artifact.** Each starts from the version that was current when it began. The first to register wins. The second no longer has the latest version as its base, so it returns to `CHANGES_REQUESTED` with a "rebase" reason, and the author reapplies the edit on top of the new version. If an approved v2 is overtaken by an approved v3 before either is released, the change behind v2 becomes `SUPERSEDED`.
* **Retirement.** Taking a product out of service registers a tombstone version and releases it. The previous version becomes `SUPERSEDED`, and `RETIRED` is for versions you deliberately withdraw without a replacement. In both cases the inactive date is required.
* **Answering "what was live on date X?"** Use the release history: the release with `activated_at <= X` and `deactivated_at > X` (or null) for that environment, and its `release_item` rows.

## Authoring flow

| Step | Owner action | What the service does | Resulting state |
| ----- | ----- | ----- | ----- |
| Create | Create a product, or a change on an existing one | Writes the change. For a new product, adds a `PRODUCT_DEFINITION` item | `DRAFT` |
| Author | Select datasets from DataHub, scaffold starter artifacts, then complete them: primary key and grain, descriptions and synonyms, ontology concepts and mapping, field exposure, edge, operations, optional extra shapes. The RDF, base SHACL, GraphQL SDL, and OpenSearch documents are generated by the compiler and not authored | Saves the working copy, with a digest per item. Reads dataset metadata from the pinned DataHub snapshot and stores only dataset URNs | `IN_PROGRESS` |
| Validate (dry run) | Press validate at any time | Writes the working copy to a temporary folder in the Ossie layout, runs the Ossie validator and platform gates, and returns a per-gate report | unchanged |
| Submit | Submit for approval | Re-runs the gates on a frozen revision, then evaluates approval rules | `SUBMITTED`, then `APPROVAL_PENDING` if the gates pass, or back to `IN_PROGRESS` with the report if they fail |
| Review | Approvers decide | Records decisions and checks separation of duties. A request for changes voids the open requirements | `APPROVED`, `REJECTED`, or `CHANGES_REQUESTED` |
| Register | Automatic when all requirements are satisfied | Registers an immutable version for each item and writes the dependency index. If another change registered a newer version of an artifact first, the change returns to `CHANGES_REQUESTED` with a "rebase" reason, and earlier approved changes it overtakes become `SUPERSEDED` | `APPROVED` |
| Release | A release manager builds a release from a DataHub snapshot plus approved versions | Compiles the bundle, stages Neptune and OpenSearch, verifies, and records the release | release `BUILDING` to `VERIFIED` |
| Publish | Release manager approves and activates | `activate_release` performs a compare-and-set on the environment, marks versions and changes `PUBLISHED` (production only), and supersedes the previous release | `PUBLISHED` |
| Cancel | Author or admin, with a reason | Marks the change cancelled. The service also refuses cancellation once a version is in a release | `CANCELLED` |

Rollback is a new activation of an earlier verified release, using the same compare-and-set.

### Proposed API

| Endpoint | Action |
| ----- | ----- |
| `POST /control/v1/products` | Create a product and its initial change |
| `POST /control/v1/changes` | Create a change |
| `GET /control/v1/datahub/datasets?domain=&platform=&q=` | Browse and search DataHub datasets (schema, owners, tags, lineage) from the pinned snapshot, so an owner can choose the datasets for a product |
| `POST /control/v1/changes/{id}:scaffold` | Generate starter artifacts (product definition, bindings, semantic model skeleton, overlay skeleton) from the selected dataset URNs |
| `PUT /control/v1/changes/{id}/items/{artifact}` | Save a working-copy item |
| `POST /control/v1/changes/{id}/validations` | Dry-run the gates on the working copy |
| `POST /control/v1/changes/{id}:submit` | Freeze a revision and start the gates |
| `POST /control/v1/changes/{id}:withdraw` | Return a submitted change to `IN_PROGRESS` |
| `POST /control/v1/changes/{id}/requirements/{rid}/decisions` | Approve, reject, or request changes |
| `POST /control/v1/changes/{id}:cancel` | Cancel with a reason |
| `GET /control/v1/changes?state=&product=` and `GET /control/v1/approvals/pending` | Worklists |
| `POST /control/v1/releases`, `:stage`, `:verify`, `:approve`, `:activate`, `:rollback` | Release lifecycle |
| `GET /control/v1/audit/changes/{id}` | The audit trail |

Every write takes an idempotency key, returns the new `row_version`, and rejects a stale one.

## Operating it

| Concern | Approach |
| ----- | ----- |
| Platform | Aurora PostgreSQL, Multi-AZ, encrypted with KMS, IAM authentication from the control-plane workloads only |
| Backup and loss | The registry is the source of truth, so use point-in-time recovery and cross-region snapshots. Also export approved versions to an S3 bucket with object lock after each registration, so every release can be rebuilt without the database |
| Access control | Check roles in the service. Add row-level security by product as defense in depth. Not implemented here |
| Growth | Hundreds of products with small text contracts is a small database. Partition `audit_event` by month if it grows |
| Optional Git mirror | A read-only, scheduled export to Git for diff, blame, and audit review. Git is never written back |
| Locks | Writes use `row_version` and the environment pointer uses compare-and-set. No long transactions during validation, because validation runs in workers outside the database |

## Verified and not verified

Verified by `test_schema.py` on a real PostgreSQL: hierarchy constraints, artifact identity, the full path from `DRAFT` to `PUBLISHED` with a changes-requested loop, illegal transitions, locked and frozen content, separation of duties, immutable versions, compare-and-set activation with a losing concurrent activation, editing a published artifact (v2 approved while v1 stays live, v1 dated and marked `SUPERSEDED` on activation with a pointer to v2, an unchanged artifact staying live), rollback to a retained release restoring v1 and dating v2, the rule that an inactive version needs a date, terminal states, stale updates, and the append-only audit log.

Not verified: approval rule evaluation, the validation workers and Ossie integration, version registration and rebase logic, release building, role checks in the API, load, and failover.
