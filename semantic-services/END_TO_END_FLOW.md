# Sunny-day flow: from registration to a query

One data product followed end to end, with nothing going wrong. It uses the reference sample (a fictional bank): the owner of **Posted Transactions** registers the product, it is approved and published, and a customer then queries it.

Assumptions:
* Party (`dp_customer_master`) and Deposits (`dp_deposit_accounts`) are already published, because the Transactions product links to accounts.
* The people are made up: **Alice** (Transactions data owner), **Carol** (second Transactions owner), **Dan** (Domain owner), **Bob** (Deposits data owner), **Sam** (security approver), **Rita** (release manager).
* The workflow and states are those in [registry/README.md](registry/README.md). The artifacts are those in [reference_sample/](reference_sample/README.md).

## At a glance

| Phase | What happens | Change state |
| ----- | ----- | ----- |
| 1. Register and author | Alice creates the product, selects its datasets from DataHub, scaffolds starter artifacts, and completes them | `DRAFT` → `IN_PROGRESS` |
| 2. Validate | Dry run, then submit. The gates pass on a frozen revision | `SUBMITTED` |
| 3. Approve | Four approval requirements are satisfied | `APPROVAL_PENDING` → `APPROVED` |
| 4. Register versions | Approved content becomes immutable versions | `APPROVED` |
| 5. Release | Rita builds, stages, verifies, approves, and activates a release | `PUBLISHED` |
| 6. Query | A customer reads C100's accounts and activity from the active release | |

## The flow

```mermaid
sequenceDiagram
    participant A as Alice (owner)
    participant CP as Control plane
    participant R as Registry (Postgres)
    participant AP as Approvers
    participant RM as Rita (release manager)
    participant PW as Publisher
    participant ST as Neptune / OpenSearch / S3
    participant DH as DataHub
    participant Q as Query service
    participant C as Customer C100

    Note over A,R: 1. Register and author
    A->>CP: Create product dp_posted_transactions
    CP->>R: Insert change CHG-1 (DRAFT)
    A->>CP: Browse and select datasets
    CP->>DH: Search datasets, read schemas, owners, classifications
    DH-->>CP: Candidates (Iceberg table, Snowflake view)
    A->>CP: Scaffold starter artifacts from the selected datasets
    CP->>R: Draft bindings, model, overlay saved (IN_PROGRESS)
    A->>CP: Complete drafts: keys, concepts, mapping, exposure, edge, operations, optional shapes
    CP->>R: Working copy saved

    Note over A,R: 2. Validate
    A->>CP: Validate (dry run)
    CP-->>A: All gates pass
    A->>CP: Submit
    CP->>R: Freeze revision 1 (SUBMITTED)
    CP->>CP: Run Ossie and platform gates on revision 1
    CP->>R: Store gate results, set APPROVAL_PENDING

    Note over AP,R: 3. Approve
    CP->>AP: Four requirements opened
    AP->>CP: Approve (each bound to revision 1)
    CP->>R: APPROVED

    Note over CP,R: 4. Register versions
    CP->>R: Immutable versions v1 for each artifact
    CP->>ST: Export each version to S3 (object lock)
    CP->>DH: Write registered versions back

    Note over RM,ST: 5. Release
    RM->>CP: Create release (DataHub snapshot + approved versions)
    CP->>DH: Pin snapshot
    CP->>CP: Compile SDL, OWL/RDF, SHACL, OpenSearch docs, query registry
    CP->>ST: Bundle and manifest to S3
    RM->>PW: Stage
    PW->>ST: Versioned graph and index
    PW->>PW: Verify (SHACL, schema and resolver compatibility)
    RM->>CP: Approve production release
    RM->>PW: Activate
    PW->>R: Compare-and-set the active release
    R-->>R: Versions and change become PUBLISHED

    Note over C,ST: 6. Query
    Q->>ST: Detect new manifest, load and verify release
    C->>Q: customer360(customerId: C100)
    Q->>Q: Authenticate, derive caller scope, authorize each section
    Q->>ST: Read governed sources (Athena, Snowflake)
    Q-->>C: Sections with freshness, release ID, trace ID
```

## Step by step

### 1. Register and author

| # | Action | Result |
| ----- | ----- | ----- |
| 1 | Alice creates the product `dp_posted_transactions` under the Transactions domain (`dom_transactions`), with its owner groups | Change `CHG-1` in `DRAFT`. The product has a stable ID and a changeable slug |
| 2 | **She chooses the datasets.** In the authoring UI (or API) she searches DataHub, filtered to her domain and the Snowflake and Glue platforms, and selects the physical datasets that serve the product: the Iceberg table `dbk_transactions.posted_transaction` as primary and the Snowflake view `dbk_txn.core.posted_transaction_v` as the approved fallback | The control plane reads their schemas, owners, tags, and lineage from the pinned DataHub snapshot. Only the dataset URNs are stored in the registry, not the columns |
| 3 | She asks the platform to **scaffold** starter artifacts from the selected datasets | State `IN_PROGRESS`. Drafts of the product definition, the bindings, an Ossie semantic model skeleton (one dataset, `source`, and a field per column with its type mapped), and an overlay skeleton. DataHub classifications such as PII are copied in, and no field is exposed until she marks it |
| 4 | She **completes the drafts** (below) | The working copy is saved and can still be edited |

What Alice completes by hand, and what the platform generates:

| Artifact | Who produces it | What Alice does |
| ----- | ----- | ----- |
| Product definition | Scaffold, then Alice | Names, owners, glossary terms |
| Bindings (logical dataset to physical URN) | Scaffold, then Alice | Confirms primary and fallback |
| Ossie semantic model | Scaffold, then Alice | Sets the primary key and grain, writes descriptions and `ai_context` synonyms and examples, adds relationships between her datasets and metrics |
| Ontology fragment and Ossie mapping | Alice | Picks existing concepts from a list (for example `Account`), or defines new ones, then maps fields to concepts. This is judgment, so it is not scaffolded |
| Overlay (GraphQL names, field exposure, masking, policy, freshness, limits) | Scaffold, then Alice | Chooses which fields to expose and their public names, and sets the policy |
| Edge to another product | Alice | Picks the target entity from published products (here, Deposit Account) and the join fields |
| Operations (approved query templates) | Alice | Writes the parameterized templates and limits |
| Extra shapes | Alice, optional | Only for rules that cannot be derived from the ontology, such as "a transaction's currency equals its account's currency" |
| **RDF/OWL (`.ttl`), base SHACL shapes, GraphQL SDL, OpenSearch documents, query registry** | **The compiler, at validation and release time** | Nothing. She previews the output in the validation report |

The `.ttl` and `.graphql` files in [reference_sample/](reference_sample/README.md) are hand-written stand-ins for compiler output, so that they could be reviewed. In the real system an owner does not write them.

The artifacts Alice writes match [reference_sample/semantic/](reference_sample/semantic) and [reference_sample/catalog/](reference_sample/catalog).

If a selected dataset's schema changes later in DataHub, the platform gates flag a missing or retyped column against the pinned snapshot, so the contract cannot drift silently.

The scaffold and the dataset browser are proposed features and are not built.

### 2. Validate

| # | Action | Result |
| ----- | ----- | ----- |
| 5 | Alice runs a dry-run validation | A per-gate report. Nothing changes in the registry |
| 6 | She submits | The working copy is frozen as **revision 1** with a digest. State `SUBMITTED`. Editing is locked |
| 7 | Validation workers run the gates on revision 1 | Ossie schema and semantic checks, SDK round trip, portability report, cross-document checks, compile and verify, and platform gates (bound URNs and columns exist in the pinned DataHub snapshot) all pass |
| 8 | The service evaluates the approval rules | State `APPROVAL_PENDING` with four requirements |

### 3. Approve

| Requirement | Why it is needed | Approver |
| ----- | ----- | ----- |
| Product owner | Any change to the product | Carol (Alice cannot approve her own submission) |
| Domain owner | The product is new | Dan |
| Target owner of the edge | The edge points to a Deposits entity | Bob |
| Security | The overlay sets access policy and masking | Sam |

Each decision is bound to revision 1. When all four are satisfied, the change moves to `APPROVED`.

### 4. Register versions

| # | Action | Result |
| ----- | ----- | ----- |
| 9 | The service registers one immutable, digest-addressed version per artifact (version 1) and fills the dependency index | Content can no longer change. A copy is exported to S3 with object lock, and the registered versions are written back to DataHub |

Nothing has been written to Neptune, OpenSearch, or ElastiCache yet. Approval records intent, and only a release reaches those stores.

### 5. Release and publish

| # | Action | Result |
| ----- | ----- | ----- |
| 10 | Rita creates a release from a pinned DataHub snapshot and the approved versions | Release `BUILDING` |
| 11 | The compiler produces GraphQL SDL, OWL/RDF, SHACL, OpenSearch documents, and the query registry, and packages a bundle with checksums and a manifest in S3 | The same inputs always give the same bundle |
| 12 | The publisher stages a versioned graph in Neptune and a versioned index in OpenSearch | Release `STAGED`. The query service still serves the old release |
| 13 | The publisher verifies the release: SHACL over the graph, schema and resolver compatibility, golden queries | Release `VERIFIED` |
| 14 | Rita approves the production release and activates it | `activate_release` swaps the active pointer with compare-and-set. The release is `ACTIVE`, the artifact versions are `PUBLISHED`, and `CHG-1` is `PUBLISHED` |

The same release goes through dev and test first. Production adds the release approval.

### 6. Query

| # | Action | Result |
| ----- | ----- | ----- |
| 15 | Each query pod sees the new manifest, loads and verifies the bundle, and swaps to it. In-flight requests finish on the release they started on | New requests are pinned to the new release |
| 16 | Customer C100 opens the app. The digital backend calls `customer360(customerId: "C100", sections: [PROFILE, DEPOSITS, TRANSACTIONS])` with the customer's token | The `customerId` identifies the subject and grants no access |
| 17 | The service authenticates the token and derives the caller context on the server: the caller's customer IDs and roles | Scope is never taken from the request |
| 18 | It authorizes each section and field for the caller, per domain and product | C100 holds roles OWNER on A1001 and A1002 and AUTHORIZED_USER on A1003. A1004 is closed and excluded |
| 19 | It picks approved operations, binds parameters, and reads in parallel with per-source deadlines: Snowflake for profile and accounts, Athena for transactions | The executor binds the permitted account IDs and ignores any caller-supplied scope |
| 20 | It assembles the response with a freshness timestamp per section, the release ID, and a trace ID | See [customer360.response.json](reference_sample/graphql/examples/customer360.response.json) |

The response contains Ava Martin's profile (email masked), three accounts with balances, and the latest posted transactions (for example `T900001`, a 54.20 USD debit on A1001), paginated with a cursor.

Afterwards, security or operations can resolve the trace ID to the release, the policy decision, and the source executions behind it. A change's full history is in the audit log.

## What is in each store at the end

| Store | Holds |
| ----- | ----- |
| Registry (Postgres) | The change (`PUBLISHED`), revision 1, gate results, approvals, immutable versions, the release (`ACTIVE`), the audit trail |
| DataHub | Catalog facts and the registered artifact versions |
| S3 | The release bundle and the active manifest, plus the object-lock export of the versions |
| Neptune and OpenSearch | The versioned graph and index for this release |
| ElastiCache | Plans and metadata, filled on demand and keyed by release |

## Not shown

This is the happy path only. A later edit to the published product is covered in [registry/README.md](registry/README.md#editing-something-that-is-already-published): it creates version 2, version 1 stays live until the release containing version 2 activates, and then version 1 is marked `SUPERSEDED` with that date. The other paths are also covered there: failed gates (back to `IN_PROGRESS`), changes requested, rejection and cancellation, a newer change overtaking an approved one, a failed verification, a lost compare-and-set race, rollback, denied or revoked access, and a stale or unavailable source.
