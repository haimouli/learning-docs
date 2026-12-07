# Repository Structure

Recommended repository topology for building and operating the Semantic Services platform described in [ARCHITECTURE.md](ARCHITECTURE.md).

## Recommendation: separate the control plane from the query plane

**Yes — separating the control plane, query service, shared contracts, aggregate refresh, and infrastructure into dedicated repositories is the recommended production topology**, especially in a regulated financial firm.

The architecture already enforces strict runtime separation between writes (control plane) and reads (query plane). Mirroring that boundary in Git gives you:

* **Blast-radius and IAM isolation in CI/CD.** Each repository assumes its own CI/CD OIDC role with least-privilege permissions—query-service pipelines never hold credentials to migrate Aurora PostgreSQL or publish to Neptune/OpenSearch, and application repositories cannot alter AWS IAM policies or KMS keys.
* **Independent release cadence and change-control windows.** The read-only query plane (customer-facing, strict SLOs and production change freezes) deploys independently from the internal control plane, authoring UI, and batch aggregate jobs.
* **Cleaner dependency isolation.** The query plane has **zero dependency** on PostgreSQL, DataHub SDKs, or incubating Apache Ossie (`0.3.0.dev0`). `ossie-loader` stays strictly inside the control plane; the query service only consumes compiled release bundles.
* **Clear team ownership.** Platform/Control-Plane engineers, Query/API engineers, Data Engineers (`aggregate-refresh`), Frontend engineers (`authoring-ui`), and SRE (`infra`) own separate backlogs, PR queues, and on-call rotations without cross-team merge noise.

> **Domain content never lives in any platform repository.** Data product contracts (Ossie models, overlays, edges, operations) are authored through the control-plane API and stored in the PostgreSQL registry. If teams want Git-style diff/blame for audits, add a separate, one-way **read-only Git mirror** exported from the registry.

## Multi-repo dependency map

Dependencies are strictly acyclic. The control plane and query service never import each other's code—they integrate exclusively through the versioned **`semantic-contracts`** package and the signed **S3 release bundle / active manifest**.

```mermaid
flowchart LR
    C["semantic-contracts<br/>(SemVer schemas, policy types, fixtures)"]
    CP["semantic-control-plane<br/>(Registry, API, workflow, validator, compiler, publisher)"]
    QS["semantic-query-service<br/>(GraphQL, NL, planner, policy, executors)"]
    AR["semantic-aggregate-refresh<br/>(Batch/incremental cache writer & reconciliation)"]
    UI["semantic-authoring-ui<br/>(Optional web UI over control-plane API)"]
    INF["semantic-platform-infra<br/>(Terraform/CDK: VPC, EKS, stores, IAM)"]
    S3[("S3 Release Bundle<br/>& Active Manifest")]

    CP -->|pins SemVer| C
    QS -->|pins SemVer| C
    AR -->|pins SemVer| C
    UI -->|OpenAPI client| CP
    CP -->|publishes| S3
    QS -->|reads active release| S3
    INF -.->|provisions runtime & IAM| CP
    INF -.->|provisions runtime & IAM| QS
    INF -.->|provisions runtime & IAM| AR
```

## Repository catalog

| Repository | Purpose | Primary owner | Runtime IAM profile | Must NOT access or import |
| ----- | ----- | ----- | ----- | ----- |
| `semantic-contracts` | Versioned shared schemas (`release-bundle`, `policy-contracts`, `observability`) and reference regression `fixtures/` | Platform architect / shared | None (library repo, publishes to internal PyPI) | Business logic, database drivers, Ossie SDK, AWS SDK |
| `semantic-control-plane` | PostgreSQL registry migrations, control-plane API, workflow state machine, Ossie validation workers, compiler, publisher, DataHub sync | Control-plane engineers | Registry RW, S3 object-lock/bundles, Neptune/OpenSearch stage, DataHub sync | Query-service code, Snowflake/Athena business-row queries |
| `semantic-query-service` | Read-only FastAPI + Strawberry `/graphql`, `/query/v1/nl`, planner, policy enforcement, Athena/Snowflake executors, release loader | Query-plane engineers | Read-only (S3 bundles, Neptune/OpenSearch read, caches, Athena/Snowflake, policy & LLM gateway) | Registry Postgres, DataHub, Ossie SDK, control-plane code, any store writes |
| `semantic-aggregate-refresh` | Scheduled/incremental pipelines populating account-grain ElastiCache aggregates and reconciliation checks | Data engineers | Lake/Snowflake read, aggregate cache keyspace write | Registry Postgres, release metadata keyspace, Neptune/OpenSearch |
| `semantic-authoring-ui` *(optional)* | Web UI for product owners and approvers (dataset picker, working-copy editor, diffs, approval worklist) | Frontend / platform engineers | Static hosting / BFF calling control-plane API only | Direct DB access, S3 bundles, serving engines |
| `semantic-platform-infra` | IaC (Terraform or CDK) for VPC/PrivateLink, EKS, Aurora, Neptune, OpenSearch, ElastiCache, S3, KMS, IRSA roles, CI/CD OIDC trust | Platform / SRE + Security | Infra provisioning role (elevated, gated approvals) | Application code |
| `semantic-registry-audit-mirror` *(optional)* | Scheduled, one-way read-only export of registered artifact versions for Git diff/blame and compliance review | Automated export bot | Export bot push only (no human writes) | Never read back by the platform |

## Per-repository layouts

### 1. `semantic-contracts`

The thin, versioned contract boundary shared across planes. Changes here follow Semantic Versioning (`MAJOR.MINOR.PATCH`) and require compatibility review from both control-plane and query-plane owners.

```text
semantic-contracts/
├── packages/
│   ├── release-bundle/         Release manifest schema, bundle format, checksum verification, version-pinning rules
│   ├── policy-contracts/       CallerContext, Scope, Purpose, Decision types shared by policy & executors
│   └── observability/          Trace ID propagation, structured logging, PII redaction rules, metric names
├── fixtures/                   Reference sample ("Dummy Bank") + sample release_manifest.json + golden test vectors
├── tests/                      Schema backward/forward compatibility tests (N vs N-1 bundles)
├── pyproject.toml
└── CODEOWNERS                  Platform architect + control-plane lead + query-service lead
```

### 2. `semantic-control-plane`

Owns the PostgreSQL registry schema and all write-plane workloads. Keeping `registry/` in the same repository as `workflow/` and `api/` guarantees schema migrations stay tightly synchronized with the only service permitted to touch the database.

```text
semantic-control-plane/
├── registry/
│   ├── migrations/             Versioned SQL migrations (starting from registry/schema.sql)
│   ├── seed/                   Org hierarchy, roles, approval rules per environment
│   └── tests/                  Embedded-Postgres workflow & guard tests (starting from registry/test_schema.py)
├── services/
│   ├── api/                    Control-plane REST API (/control/v1/*); generates OpenAPI spec
│   ├── workflow/               State machine, approval-rule evaluator, version registration, rebase/supersede
│   ├── validation-worker/      Two-stage DAG worker pool (Stage A per-artifact fan-out + digest cache; Stage B barrier), KEDA-scaled
│   ├── outbox-worker/          Post-approval async fan-out: S3 object-lock export, DataHub write-back, notifications, Git mirror
│   ├── compiler/               Map-reduce compiler (parallel per-product modules/docs + single deterministic bundle assembly)
│   ├── validator/              Ossie gates, JSON schemas for overlay/bindings/edges/operations, SQL AST checks
│   ├── publisher/              Parallel stage (Neptune Bulk Loader + OpenSearch bulk), parallel verify, CAS activate, cache pre-warmer
│   └── datahub-sync/           Platform/domain-sharded snapshot pinning and URN reconciliation
├── libs/
│   └── ossie-loader/           Pinned Ossie SDK wrapper & mapping reader (isolated to control plane only)
├── ci/                         Separate image builds & deploy stages per service; OpenAPI artifact publish
└── CODEOWNERS                  Control-plane team (+ Security for validator/approval rules)
```

### 3. `semantic-query-service`

Owns the latency-sensitive, read-only runtime. Depends only on `semantic-contracts` and S3 release bundles—never on Postgres, DataHub, or Apache Ossie.

```text
semantic-query-service/
├── app/
│   ├── api/                    FastAPI + Strawberry: /graphql, /query/v1/nl, /query/v1/release, platform module
│   ├── release-loader/         Polls/detects active manifest, verifies checksums, hot-swaps release atomically
│   ├── planner/                Typed operation planner, limits/depth/cost enforcement, release-keyed plan cache
│   ├── policy/                 Token auth, server-derived caller context, entitlement client, field filter (fail-closed)
│   ├── executors/              Athena & Snowflake parameterized executors, router, bounded fan-out, circuit breakers
│   └── nl/                     OpenSearch/Neptune metadata retrieval, redacted LLM gateway client, plan validator
├── tests/
│   ├── unit/                   Planner, policy derivation, cursor pagination, scope injection
│   ├── contract/               Loads fixtures from semantic-contracts; verifies compatibility with N and N-1 bundles
│   └── security/               Cross-domain boundary, revocation with cached plans, prompt injection, non-disclosure
├── ci/                         Build, security scan, contract tests, progressive rollout (canary/blue-green)
└── CODEOWNERS                  Query-plane team (+ Security for app/policy and app/nl)
```

### 4. `semantic-aggregate-refresh`

Owns durable-to-cache aggregate materialization and reconciliation. Separated because it uses data-engineering tooling, runs on a batch/streaming schedule, and uses its own cache-writer IAM role.

```text
semantic-aggregate-refresh/
├── jobs/
│   └── posted_activity_30d/    Account-grain 30-day totals (SQL/Spark/dbt) + watermark & out-of-order guards
├── publisher/                  Writes versioned, TTL-bounded entries to ElastiCache aggregate keyspace
├── reconciliation/             Scheduled drift checks comparing cached totals against Snowflake/Iceberg
├── tests/                      Revocation, deletion, stale/out-of-order event, and cache-key isolation tests
└── CODEOWNERS                  Data engineering team
```

### 5. `semantic-authoring-ui` *(optional)*

Can start as a folder inside `semantic-control-plane` if the same team builds it, or as its own repository if owned by a frontend team. It consumes the OpenAPI spec published by `semantic-control-plane`.

```text
semantic-authoring-ui/
├── src/                        Dataset browser, scaffold flow, contract editor, diff viewer, approval worklist
├── api-client/                 Generated TypeScript client from semantic-control-plane OpenAPI spec
└── tests/                      E2E workflow tests against mocked/dev control-plane API
```

### 6. `semantic-platform-infra`

Owns all AWS infrastructure, networking, and IAM boundaries. Separating IaC prevents application changes from widening IAM permissions or modifying network security groups.

```text
semantic-platform-infra/
├── modules/
│   ├── network/                VPC, private subnets, VPC endpoints, PrivateLink
│   ├── eks/                    Cluster, node groups, IRSA roles per workload
│   ├── stores/                 Aurora PostgreSQL, Neptune, OpenSearch, ElastiCache, S3 (bundles + object-lock), KMS
│   └── ci-oidc/                Per-repository OIDC trust policies & least-privilege deploy roles
├── envs/
│   ├── dev/
│   ├── test/
│   └── prod/
└── CODEOWNERS                  SRE / Platform team + Security (required for IAM/KMS/network)
```

### 7. Documentation (`semantic-architecture-docs` or inside `semantic-contracts`)

Keep [ARCHITECTURE.md](ARCHITECTURE.md), ADRs, runbooks, and [NAMING_STANDARDS.md](NAMING_STANDARDS.md) either in a lightweight `semantic-platform-docs` repo or under `docs/` in `semantic-contracts` so every service repo references one versioned home for ADRs and runbooks.

## Managing the multi-repo contract boundary

Multi-repo splits fail when shared contracts break silently. Prevent lockstep deployments with four rules:

1. **Additive-first `release-bundle` evolution.** New optional fields bump `MINOR`; breaking changes bump `MAJOR` and require a dual-read window where `semantic-query-service` supports both `N` and `N-1` bundle schema versions before `semantic-control-plane` emits `N` in production.
2. **Explicit compatibility header in the manifest.** Every S3 `release_manifest.json` declares `bundleSchemaVersion` and `minQueryServiceVersion`. The publisher's `:verify` gate and the query service's `release-loader` both reject incompatible releases before activation or hot-swap.
3. **Cross-repo contract tests in CI.** `semantic-control-plane` compiles the `semantic-contracts` fixture into a bundle and validates its schema; `semantic-query-service` loads the fixture bundle from the pinned `semantic-contracts` version and executes golden queries + policy tests.
4. **No transitive runtime bloat in `semantic-contracts`.** Keep `semantic-contracts` pure Pydantic/dataclass schemas and JSON fixtures so bumping it never drags heavy dependencies (SQLAlchemy, Ossie, FastAPI, boto3) across planes.

## Multi-repo vs. monorepo trade-offs (and phased adoption)

| Dimension | Multi-repo (recommended for production) | Monorepo with per-folder pipelines |
| ----- | ----- | ----- |
| CI/CD & IAM blast radius | Hard Git + OIDC role boundary per plane | Relies on path filters and pipeline discipline |
| Security & audit scope | Cleanly separates write plane, read plane, and IaC for reviews | Auditors must verify path-level isolation rules |
| Early prototyping speed (Phase 0–1) | Slightly higher overhead while `release-bundle` evolves | Faster atomic refactors across compiler and loader |
| Cross-team ownership | Natural fit for Control Plane, Query, Data Eng, and SRE | Requires strict `CODEOWNERS` governance |
| Dependency hygiene | Enforces zero Ossie/Postgres leakage into query plane | Easy to accidentally import across folders |

### Pragmatic phased path

* **If the firm enforces strict repo-level CI/CD OIDC roles and change governance from day 1:** Start immediately with **4 core repos**: `semantic-platform-infra`, `semantic-contracts`, `semantic-control-plane`, and `semantic-query-service`. Add `semantic-aggregate-refresh` in Phase 6 and `semantic-authoring-ui` when UI work begins.
* **If a small team (4–6 engineers) is building the Phase 0–1 walking skeleton:** You may prototype `control-plane` + `contracts` + `query-service` together only until the `release-bundle` schema freezes at the end of Phase 1, keeping `semantic-platform-infra` separate from day 1—then split `semantic-query-service` and `semantic-contracts` out before Phase 2/3 production hardening.
