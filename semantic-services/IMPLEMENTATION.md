# Implementation plan

Plan to build the Semantic Services platform described in [SEMANTIC_SERVICES_TUTORIALS.md](SEMANTIC_SERVICES_TUTORIALS.md), using [reference_sample/](reference_sample/README.md) as the reference artifacts. This is a plan only. Durations, team sizes, and tooling choices are proposals for review, not commitments.

## Principles

1. **Walking skeleton first.** Get one synthetic product from authoring through approval and a release to an authorized GraphQL read in a test environment before widening.
2. **Control plane and query plane are separate.** Separate code, deployments, identities, and release cadence. The only contract between them is the signed release bundle and the active manifest.
3. **The query plane reads a release and never calls DataHub or the registry per request.** Every derived store can be rebuilt from a pinned DataHub snapshot plus approved artifacts.
4. **Domain content is data, not platform code.** A new domain or data product is onboarded through the registry workflow, with no platform code change. Phase 7 proves this with a non-customer domain.
5. **Fail closed.** Authorization is evaluated on every request, including requests that use a cached plan.
6. **Pin and verify external dependencies.** Apache Ossie is incubating (spec `0.3.0.dev0`). DataHub version and edition are confirmed in Phase 0.
7. **The registry is the system of record for contracts.** Data products and their contracts live in PostgreSQL with an enforced change workflow. See [registry/README.md](registry/README.md).

## Proposed repository layout

One monorepo for platform code, with independent build and deploy pipelines per top-level folder. Domain content is not in the repo. It lives in the registry database and is authored through the control-plane API.

```
semantic-services-platform/
├── registry/                         PostgreSQL system of record for products and contracts
│   ├── migrations/                   Versioned schema migrations (start from registry/schema.sql)
│   ├── seed/                         Org hierarchy, roles, and approval rules per environment
│   └── tests/                        Schema and workflow guard tests (start from registry/test_schema.py)
├── control-plane/                    Writes. Own deployment, own IAM
│   ├── api/                          Products, changes, validation, approvals, releases, audit lookup. OpenAPI is generated from this code
│   ├── workflow/                     State machine service, approval-rule evaluation, version registration, rebase and supersede logic
│   ├── validation-worker/            Polls queued gates, writes artifacts to a temp folder in the Ossie layout, runs the validator and platform gates
│   ├── compiler/                     Ossie to GraphQL SDL, OWL/RDF, SHACL, OpenSearch docs, query registry
│   ├── validator/                    Ossie gates, platform gates, and JSON schemas for overlay, bindings, edge, and operations artifacts (from reference_sample/tools/validate_sample.py)
│   ├── publisher/                    EKS worker: stage, verify, activate (compare-and-set), rollback
│   └── datahub-sync/                 Reconciliation, snapshot pinning, write-back of registered versions
├── query-service/                    Reads. Own deployment, read-only IAM
│   ├── api/                          FastAPI + Strawberry: /graphql, /query/v1/nl, /query/v1/release, and the base `platform` GraphQL module
│   ├── planner/                      Typed operation planner and plan cache
│   ├── policy/                       Caller context, entitlement client, scope derivation, field filter
│   ├── executors/                    Athena and Snowflake template executors, router, fan-out, circuit breakers
│   ├── nl/                           Intent resolution, LLM gateway client, redaction
│   └── release-loader/               Loads, verifies, and hot-swaps the active release
├── authoring-ui/                     Optional web UI for owners over the control-plane API
├── aggregate-refresh/                Batch or incremental writer to the aggregate cache. Own IAM
├── libs/                             Shared, versioned packages with no business logic
│   ├── release-bundle/               Release manifest schema, bundle format, manifest read/verify, checksums, version pinning. The one interface between the control plane and the query service
│   ├── ossie-loader/                 Pinned Ossie SDK wrapper and mapping-document reader
│   ├── policy-contracts/             Scope, purpose, and decision types shared by policy and executors
│   └── observability/                Trace ID, structured logs, redaction, metrics
├── infra/                            Infrastructure as code (Terraform proposed; CDK if firm standard)
│   ├── network/                      VPC, subnets, endpoints, PrivateLink
│   ├── eks/                          Cluster, node groups, IRSA roles per workload
│   ├── stores/                       Aurora PostgreSQL, Neptune, OpenSearch, ElastiCache, S3 buckets, KMS
│   ├── pipelines/                    CI/CD roles, environment promotion
│   └── envs/                         dev, test, prod variable sets
├── ci/                               Pipeline definitions for platform code and reusable gate steps
├── tools/                            Local scripts and sample data generators
├── fixtures/                         Reference content (the reference sample) loaded into a test registry
├── docs/
│   ├── adr/                          Decision records
│   ├── runbooks/                     Release, rollback, revocation, incident
│   └── reference/                    The v7 instructions
└── CODEOWNERS                        Platform code ownership only
```

Not stored in the repo or the registry: generated artifacts (SDL, RDF, SHACL, OpenSearch documents, the edge index, the assembled ontology), which live in the release bundle, and physical dataset metadata, which stays in DataHub and is read from the pinned snapshot.

Why this split:

| Boundary | Reason |
| ----- | ----- |
| Registry (Postgres) vs repo | Hundreds of products with different owners and approvers need an enforced workflow, queries across owners and dependencies, and no repository growth. The database, not convention, enforces the lifecycle and separation of duties |
| `control-plane/` vs `query-service/` | Different identities (write vs read-only), failure domains, and release cadence. The query service never imports control-plane code and never connects to the registry |
| `workflow/` vs `validation-worker/` | Validation is slow and uses the Ossie toolchain, so it runs in workers outside database transactions. The workflow service only records results and moves states |
| `libs/` | The only shared code. It holds contracts and utilities, and it is versioned so both planes can upgrade independently |
| `aggregate-refresh/` separate | A third write identity (cache writer) with its own schedule and failure handling |
| `fixtures/` | The reference sample becomes the regression fixture for the registry, validators, and compiler |

The reference sample is organized by layer. In the real system its content is loaded into the registry as artifacts per product, and `physical_datasets.yaml` is dropped in favor of DataHub.

## Scale assumptions

Proposed working assumptions: thousands of physical datasets and hundreds of data products (roughly 10 per product). Revisit them in Phase 0.

| Concern | Approach |
| ----- | ----- |
| Repository size | Not a concern. Domain content is not in the repo |
| Registry size | Hundreds of products with small text contracts and a few hundred versions each is a small database. Partition the audit table by month if it grows |
| Validation time | Validate the changed products and their dependents, found through `artifact_dependency`. Run the full compile and verify only in the release pipeline |
| Ontology | One document per Ossie spec, and no cross-ontology import. Store per-product and enterprise ontology fragments as artifacts, and have the compiler assemble one document that must pass the Ossie validator. Untested, so prove it in Phase 1 or fall back to per-domain ontologies and accept the cross-reference limits |
| Edges | One artifact per edge. A generated index is built at compile time |
| Physical metadata | Read from the pinned DataHub snapshot. A gate checks that every bound URN and column exists |
| Release size | Compile the full release, but track per-product content digests so unchanged products can be reused between releases |
| Load of stores | Staging writes only changed documents where the store supports it, and a full rebuild remains possible from a snapshot |

## Authoring, approval, and publication

Data owners work through the control-plane API (and optionally a UI). The workflow, its states, the data model, and the approval rules are in [registry/README.md](registry/README.md), with the schema in [registry/schema.sql](registry/schema.sql). The schema has been exercised on a real PostgreSQL by `registry/test_schema.py`. The service code around it is not built.

Lifecycle of a change: `DRAFT` → `IN_PROGRESS` → `SUBMITTED` → `APPROVAL_PENDING` → `APPROVED` → `PUBLISHED`, with `CHANGES_REQUESTED`, `REJECTED`, `CANCELLED`, and `SUPERSEDED` as side paths.

| Step | What happens |
| ----- | ----- |
| Create and author | The owner creates a product or a change and edits a working copy of the contracts. Dry-run validation can run at any time |
| Submit | The working copy is frozen as a revision. Validation gates run on the revision. A failure returns the change to `IN_PROGRESS` with the report |
| Approve | Approval rules produce requirements (product owner, domain owner, ontology steward, security, target owner of an edge). Decisions bind to the revision, and the submitter cannot approve their own |
| Register | Approved items become immutable, digest-addressed versions. The dependency index is updated |
| Release | A release is built from a pinned DataHub snapshot and approved versions, compiled into a bundle, staged to Neptune and OpenSearch, and verified |
| Publish | A release manager approves and activates the release through compare-and-set. Production activation marks versions and changes `PUBLISHED` |

Approval never writes to Neptune, OpenSearch, or ElastiCache. Writing at approval time would let a query see a graph from one version and an index from another, interleave several approved changes with no consistent release, and skip verification of the whole assembled release.

### What is stored where, and when

| Store | Content | Written by | When | Role |
| ----- | ----- | ----- | ----- | ----- |
| Aurora PostgreSQL registry | Products, change workflow, immutable artifact versions, approvals, releases, audit | Control-plane API and workflow service | Throughout authoring and release | System of record for contracts |
| S3 object-lock export | Copy of each registered version | Workflow service | After registration | Recovery path that does not depend on the database |
| DataHub | Catalog facts and the registered artifact versions | `datahub-sync` | After registration and on reconciliation | Metadata source of truth |
| S3 release bundles and manifest | Compiled artifacts, checksums, and the active manifest pointer | Publisher | Release build and activation | What the query service loads |
| Neptune | RDF/OWL graph and SHACL-validated bindings | Publisher | Stage (versioned graph) | Derived. Rebuildable |
| OpenSearch | Terms, synonyms, field and operation documents (release-tagged) | Publisher | Stage (versioned index) | Derived. Rebuildable |
| ElastiCache plans and metadata | Release-keyed plan and term cache | Query service on demand, optionally pre-warmed by the publisher after activation | After activation | Disposable. Never a source of truth |
| ElastiCache aggregates | Customer aggregates | `aggregate-refresh` | On the refresh schedule | Separate keyspace, not release metadata |

Caching rules: caches are keyed by release ID, so activating or rolling back never serves stale entries from another release. Entitlements and revocations are not cached with plans and are checked on every request.

### Registry trade-offs

Compared with keeping contracts in Git, the registry gives an enforced workflow, queries across owners and dependencies, and a small footprint. It gives up pull-request review, CODEOWNERS routing, diff, blame, and offline editing, so the platform must provide diff, review, and approval screens or APIs. A read-only Git mirror can be added for audit and diff. Losing the database loses the source of truth, so the registry needs point-in-time recovery, cross-region snapshots, and the S3 object-lock export.

## Workload and identity map

| Workload | Runs on | Writes | Reads | IAM |
| ----- | ----- | ----- | ----- | ----- |
| Query API | EKS | Nothing in stores. Audit and metrics only | Active manifest and release bundle, Neptune, OpenSearch, plan cache, aggregate cache, Athena, Snowflake, enterprise policy and LLM gateway | Read-only role |
| Control-plane API and workflow service | EKS | Registry database (Aurora PostgreSQL), S3 object-lock export, DataHub write-back | DataHub, registry | Registry read-write role |
| Validation worker | EKS | Validation results in the registry | Registry (working copy and revision items) | Registry role limited to validation tables |
| Publisher worker | EKS | Neptune, OpenSearch (staged versions), S3 bundles and active manifest, release status in the registry | Registry (approved versions), release bundles | Stage and activate role |
| Aggregate refresh | EKS or scheduled job | Aggregate cache keyspace | Lake or Snowflake durable aggregates | Cache write role |
| CI/CD | Pipeline runner | Platform images and infrastructure | Platform repository | Pipeline role, no runtime or registry access |

## Phases

Phases overlap where noted. Exit criteria are testable and are the only gate to the next phase. Durations are proposed for a team of roughly 6 to 8 engineers and should be re-estimated after Phase 0.

### Phase 0: Decisions and foundations (about 2 to 3 weeks)

**Goal:** Resolve the decisions that would otherwise force rework, and stand up the repository and environments.

| Work | Detail |
| ----- | ----- |
| Decision records | See "Decisions needed" below. At minimum: registry platform (Aurora PostgreSQL) and recovery targets, DataHub version and edition, Ossie pin, IaC tool, release bundle format, identity source and caller context, policy engine, approval rules and roles, single vs split ontology |
| Repository and CI | Create the platform monorepo, CODEOWNERS, branch protection, and a build for each top-level folder |
| Environments | Provision dev with network, EKS, Aurora PostgreSQL, and one S3 bucket. Defer Neptune, OpenSearch, and ElastiCache until Phase 2 |
| Ossie dependency | Pin the Ossie spec, validator, and Python SDK. Add a scheduled job that runs the compliance and validator suites against the pinned version and reports drift |
| Roles and approvals | Map IdP groups to registry roles, and agree the first approval rules and the minimum approvers per product (separation of duties needs at least two) |
| Reference fixture | Take `registry/schema.sql` and `registry/test_schema.py` as the starting point. Keep the reference sample as the first fixture |
| Scale assumptions | Confirm the counts (datasets, products, edges, owners) |

**Exit:** ADRs approved. The registry schema deploys to dev through migrations and its tests pass in CI. Dev environment reachable.

### Phase 1: Registry, contracts, and validation (about 5 to 7 weeks)

**Goal:** Let an owner author contracts, validate them, and turn approved versions into a verified, immutable release bundle.

| Component | Deliverable |
| ----- | ----- |
| `registry/` | Production migrations, seed data for the org hierarchy, roles, and approval rules. Load the three sample products as a fixture |
| `control-plane/workflow` | State machine service over the database guards: create, edit working copy, submit and freeze a revision, evaluate approval rules into requirements, record decisions, register immutable versions, fill the dependency index, rebase and supersede logic |
| `control-plane/validation-worker` | Queue polling, temp-folder materialization in the Ossie layout, Ossie gates 1 to 5, platform gates, and reports stored per revision and gate |
| `control-plane/validator` | Ossie and platform gates as a library and CLI that validate changed products and their dependents. Check that every bound physical URN and column exists in the pinned DataHub snapshot. Productionize `reference_sample/tools/validate_sample.py` |
| Ontology assembly | Assemble the enterprise and per-product fragments into one Ossie ontology document and run the Ossie validator on the result. Decide from this prototype whether to keep the fragment approach |
| `control-plane/compiler` | Generate GraphQL SDL, OWL/RDF, SHACL, OpenSearch documents, and the query registry from registered versions. Diff the output against the sample |
| `control-plane/datahub-sync` | Scheduled reconciliation baseline: pin a snapshot digest, check that referenced URNs exist, and write registered artifact versions back. Event hooks are optional and deferred |
| `libs/release-bundle` | Bundle and manifest format with checksums, Ossie spec and validator versions, and the DataHub snapshot digest |

**Exit:**
* An owner can take a change from `DRAFT` to `APPROVED` through the service, and a change that breaks an Ossie document, an edge, an overlay reference, or a SHACL rule is returned to `IN_PROGRESS` with a report.
* The right approvers are required for each artifact kind, the submitter cannot approve their own change, and a resubmission needs fresh approvals.
* The compiler reproduces the sample's GraphQL schema and SHACL results from registered versions.
* The same registered versions produce a byte-identical bundle.

**Risks:** Ossie to RDF/OWL compiler is custom work (evaluate `apache/ossie-converters` first). Ossie's SDK does not parse mapping documents yet, so the validator is the gate for them.

### Phase 2: Release lifecycle and authoring API (about 5 to 7 weeks; starts after Phase 1 compiler works)

**Goal:** Stage and activate releases safely, with rollback, and give owners an API and screens to work through.

| Component | Deliverable |
| ----- | ----- |
| `infra/stores` | Neptune, OpenSearch, ElastiCache, and S3 buckets with KMS in dev and test. Aurora PostgreSQL in test and prod with PITR and cross-region snapshots |
| `control-plane/api` | The endpoints in `registry/README.md`: products, DataHub dataset browse and scaffold, changes, working-copy items, validations, submit and withdraw, decisions, cancel, worklists, releases, audit. Idempotency keys, `row_version` checks, and trace IDs on every write |
| `authoring-ui` | Owner and approver screens: DataHub dataset picker, scaffold, working copy editor with validation reports and a preview of generated artifacts, diff against the current version, approval worklist, and change history. Start with the minimum, or ship API-only first |
| `control-plane/publisher` | Stage Neptune and OpenSearch versions, verify them, check resolver and schema compatibility, activate through `activate_release`, roll back to a retained release |
| Release approval | Production release needs a release manager approval recorded in `release_approval` |
| Recovery | S3 object-lock export after each registration, and a drill that rebuilds a release without the database |
| IAM | Separate registry, validation, and stage-activate roles. Prove the query plane's role cannot reach the registry or write to the stores |
| Runbooks | Release, rollback, failed staging, and manual override |

**Exit:**
* A release can be staged, verified, activated, and rolled back in test, and a failed verification leaves the active release untouched.
* Two concurrent activations result in one winner (compare-and-set test, already covered at the database level).
* Retried publication is idempotent.
* The audit lookup resolves a trace ID to the release, and a change to its full transition history.
* An approved change leaves Neptune, OpenSearch, and ElastiCache untouched until a release is staged.
* The registry can be restored from a snapshot, and a release can be rebuilt from the S3 export.

### Phase 3: Query service pilot, one transaction product (about 5 to 7 weeks; can start in parallel with Phase 2 using a fixture bundle)

**Goal:** A real authorized GraphQL read against one serving engine.

| Component | Deliverable |
| ----- | ----- |
| `query-service/release-loader` | Load and verify the active release, hot-swap with in-flight requests pinned to their release |
| `query-service/api` | `/graphql` with the platform module and `postedTransactions`. Introspection filtered by scope, depth and cost limits, persisted-operation policy |
| `query-service/policy` | Caller context from the authenticated identity, server-derived scope, entitlement client, field filter. Fail closed |
| `query-service/executors` | One engine (Athena or Snowflake, per the ADR) with parameterized templates, keyset pagination, per-source deadlines, and a circuit breaker |
| `libs/observability` | Trace ID, audit record with release ID, policy decision, and source execution. Redaction rules |

**Exit:**
* An authorized caller gets a correct, paginated result. A caller without scope gets a denial that does not disclose the product.
* The executor ignores any caller-supplied scope.
* p95 latency and error rate are measured against proposed targets.
* A security review of the policy path finds no unresolved high findings.

### Phase 4: Customer 360 slice, three domains (about 6 to 8 weeks)

**Goal:** Cross-domain reads with per-domain entitlements.

| Component | Deliverable |
| ----- | ----- |
| `product definitions` | Party, Deposits, and Transactions registered in dev and test through the workflow, with real or realistic synthetic sources |
| Edges | Both sample edges registered as artifacts, approved by both owners, with change notification and the deprecation window |
| `query-service` | `customer`, `depositAccount`, relation fields from edges, `customer360` with section freshness and per-section failure policy, bounded parallel fan-out |
| Policy | Role-based access per account (owner, joint owner, authorized user, beneficiary) evaluated per domain and product |
| Tests | Joint ownership, relationship change, revoked access, cross-domain permission boundary, source timeout, stale section |

**Exit:** The Customer 360 example returns correct sections for each sample caller. An account the caller is not entitled to is absent without disclosure. One domain failing does not hide the others, except where the failure policy is fail-closed.

### Phase 5: Natural-language endpoint (about 4 to 6 weeks)

**Goal:** Intent to approved operation, with deterministic authorization.

| Component | Deliverable |
| ----- | ----- |
| `query-service/nl` | Intent resolution from OpenSearch candidates and Neptune term lookups, LLM gateway client with redacted prompts, typed plan output |
| `query-service/planner` | Validate the plan, bind an approved operation, enforce limits, plan cache keyed by release and scope |
| `/query/v1/nl` | Execute, plus `planOnly=true` |
| Tests | Ambiguous intent, unsupported request, identity ambiguity, prompt injection attempts, and a model returning an unapproved operation |

**Exit:** The model can only propose an approved operation and arguments. Every executed plan passes the same policy gate as typed queries. Cached plans are re-authorized on every request.

### Phase 6: Aggregates and measured performance (about 4 to 6 weeks)

**Goal:** One aggregate-serving use case that is justified by measurement.

| Component | Deliverable |
| ----- | ----- |
| `aggregate-refresh` | Account-grain 30-day totals from the durable source into a separate keyspace, with watermark, version, TTL, and out-of-order protection |
| `query-service` | `postedActivity30d` with fresh hit, stale hit, miss, and failed refresh behavior. Authorize before lookup |
| Reconciliation | Compare cached totals with source on a schedule |
| Capacity | Load test the live fan-out path and the aggregate path. Record the numbers that would justify moving to a materialized Customer 360 read model |

**Exit:** The aggregate path meets its freshness limit and beats the live path on the measured metric. Revocation and deletion tests pass, and a restricted account's total never reaches a caller authorized for a subset.

### Phase 7: Domain expansion and production hardening (about 8 to 12 weeks)

**Goal:** Broaden coverage, prove generality, and meet production controls.

| Work | Detail |
| ----- | ----- |
| Domains | Cards, mortgages, and investments (investments need their own valuation timestamp) |
| Generality proof | Onboard one non-customer domain using only the registry workflow. No platform code change is the acceptance test |
| Hierarchy | Add a Sub-LoB restructuring test that renames a path and verifies that public API names and IRIs do not change |
| Resilience | Multi-AZ, backup and restore for Neptune and OpenSearch, rebuild-from-snapshot drill, regional DR decision |
| Security | Penetration test, secrets and encryption review, PII handling audit for LLM calls, indexes, caches, traces, and audit records |
| Operations | SLOs, alerting, on-call runbooks, cost per request report, capacity plan |
| Promotion | dev, test, prod with approvals. Production change freeze and emergency revocation procedure |

**Exit:** Production readiness review passed. The generality test passes. A full rebuild from snapshot and artifacts meets the recovery target.

## Dependencies and parallelism

| Track | Can start | Needs |
| ----- | ----- | ----- |
| Repository, CI, Ossie pin | Phase 0 | ADRs |
| Registry schema and migrations | Phase 0 | Registry ADR, roles, and approval rules |
| Workflow service, validation worker, compiler | Phase 1 | Registry in dev |
| Publisher and stores | Phase 2 | Compiler output (bundle format) |
| Authoring API and UI | Phase 2 | Workflow service |
| Query service pilot | Phase 3, using a fixture bundle | Bundle format and policy contract |
| Infra for Neptune, OpenSearch, ElastiCache | Phase 2 | Network and EKS |
| NL | Phase 5 | OpenSearch, Neptune, LLM gateway access, Phase 3 policy gate |
| Aggregates | Phase 6 | Phase 4 working reads, cache infrastructure |

Phases 2 and 3 can run in parallel if the bundle format (`libs/release-bundle`) is frozen at the end of Phase 1.

## Decisions needed

| Decision | Needed by | Options and notes |
| ----- | ----- | ----- |
| Registry as the system of record | Phase 0 | Aurora PostgreSQL (proposed), Git, or Git with an API front door. The Postgres option gives an enforced workflow but costs you PR review, diff, and CODEOWNERS, which the platform must replace. Reuse an existing firm metadata change workflow if there is one |
| Registry recovery targets | Phase 0 | RPO and RTO, cross-region snapshots, S3 object-lock export, and whether to add a read-only Git mirror |
| Roles, groups, and approval rules | Phase 0 | IdP group to role mapping, the starting approval rules, and a minimum of two approvers per product |
| DataHub version, edition, and Logical Models support | Phase 0 | Determines native features and how registered versions are written back |
| Ossie version to pin and how to track drift | Phase 0 | Incubating. Plan for spec changes |
| Single ontology vs per-domain ontologies | Phase 1 | Ossie has no cross-ontology import. Sample uses one with IRI prefixes. At hundreds of products, store fragments as artifacts and assemble one document, and prove it in Phase 1 |
| Incremental release builds | Phase 2 | Rebuild everything per release, or reuse per-product digests for unchanged products |
| Authoring UI scope | Phase 2 | API only first, or a minimum UI for owners and approvers |
| Ossie to RDF/OWL: build, or adopt a converter | Phase 1 | Evaluate `apache/ossie-converters` first |
| IaC tool | Phase 0 | Terraform or CDK, per firm standard |
| Customer identity source and caller context shape | Phase 0 | Which service issues party ID, token claims, how roles map to scopes |
| Policy engine and entitlement API | Phase 0 | Enterprise service, or embedded engine |
| First serving engine | Phase 3 | Athena on Iceberg or Snowflake views. Pick one primary per product |
| REST vs GraphQL for the control plane | Phase 2 | REST with OpenAPI is the default in v7 |
| Neptune RDF vs property graph | Phase 2 | Revisit if there is no RDF requirement |
| Live fan-out vs materialized read model | Phase 6 | Decide from measured numbers |
| Approver for shared concepts such as `Customer` | Phase 1 | Enterprise ontology stewards |
| Pending transactions in scope | Phase 4 | Sample excludes them |

## Testing strategy

| Level | What | Where |
| ----- | ----- | ----- |
| Artifact | Ossie validator, portability report, compiler determinism, SHACL positive and negative sets | Per-product test fixtures stored as `TEST_FIXTURE` artifacts, `control-plane/validator` |
| Registry | Workflow guards, separation of duties, immutability, compare-and-set activation, migrations, restore | `registry/tests` (start from `registry/test_schema.py`) |
| Contract | OpenAPI conformance for the control plane, GraphQL schema diff against the previous release | `ci/` |
| Unit | Planner, policy derivation, template binding, pagination cursors | each service |
| Integration | Publisher against real Neptune and OpenSearch in test, executors against Athena and Snowflake test data | test environment |
| Security | Scope injection, alias and depth abuse, cross-domain boundary, revocation with cached plans, cache key isolation, prompt injection | Phases 3 to 6 |
| Performance | Latency, concurrency, and cache behavior with the proposed capacity model | Phases 3 and 6 |
| Resilience | Failed staging, concurrent activation, source timeout, stale source, rebuild from snapshot | Phases 2 and 7 |

## Risks

| Risk | Impact | Mitigation |
| ----- | ----- | ----- |
| Ossie changes before a stable release | Rework in the compiler and validators | Pin versions, isolate access behind `libs/ossie-loader`, scheduled drift job |
| Ontology-to-RDF compiler is more work than expected | Phase 1 slips | Time-box the converter evaluation, start with the constructs the sample uses |
| Ontology fragment assembly does not scale or is unsupported by tooling | One shared document becomes a bottleneck | Prototype in Phase 1 with realistic volume. Fall back to per-domain ontologies and accept the cross-reference limits |
| CI does not stay incremental as hundreds of products depend on shared concepts | Slow validation | Compute dependents from `artifact_dependency`, cache validation results by digest, run the full verify only at release |
| The registry becomes a single point of loss | Loss of the source of truth | PITR, cross-region snapshots, S3 object-lock export of every version, and a tested rebuild drill |
| Workflow rules differ from what teams expect | Slow adoption, workarounds | Make approval rules data, show the reason on every requirement, pilot with two owner teams before rollout |
| Owners miss PR-style diff and review | Poor review quality | Provide diff against the current version in the API and UI, and an optional read-only Git mirror |
| Separation of duties blocks small teams | Changes stall | Require at least two approvers per product, with the domain owner as backstop |
| Source teams cannot supply entitlement data | Blocks Phase 3 policy | Agree the caller context and entitlement API in Phase 0 |
| Cross-domain edge approvals are slow | Blocks Phase 4 | Two-owner approval workflow in the control plane, plus a named backstop approver |
| Athena or Snowflake latency misses targets | Phase 3 and 6 | Measure early, keep one approved fallback binding, evaluate the aggregate path |
| Scope creep to many domains before the platform is stable | Quality | Hold at three domains until Phase 4 exit |
| LLM behavior and cost | Phase 5 | Plan-only mode, strict approved-operation validation, redaction, budget limits |

## Staffing (proposed)

| Role | Focus |
| ----- | ----- |
| Platform lead / architect | Contracts, decisions, review |
| 2 engineers | Control plane (workflow, validation, compiler, publisher, API) |
| 2 engineers | Query service (planner, policy, executors, NL) |
| 1 platform / SRE | Infra, Aurora PostgreSQL, IAM, observability, runbooks |
| 1 engineer (part time to start) | Authoring UI |
| 1 data engineer | Aggregate refresh, source bindings, reconciliation |
| Domain data owners (part time) | Contracts, approvals, test data |
| Security (part time) | Policy review, penetration test, threat model |

## First two weeks

1. Hold the Phase 0 decision workshop and record the ADRs, starting with the registry decision and the approval rules.
2. Create the platform monorepo from the layout above.
3. Stand up Aurora PostgreSQL in dev, apply `registry/schema.sql` as the first migration, and run `registry/test_schema.py` in CI.
4. Add the pinned Ossie validator and `reference_sample/tools/validate_sample.py` as the first validation gate.
5. Freeze a draft of the release bundle and manifest format so Phases 2 and 3 can run in parallel.
