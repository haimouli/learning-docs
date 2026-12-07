# Semantic Services Platform Architecture

Architecture specification for a read-only **Semantic Services platform** on AWS for a financial firm. The platform is domain-agnostic and serves governed semantic reads across every LoB, Sub-LoB, and domain through typed GraphQL and natural-language APIs. **Customer 360 is use case 1**, not the scope of the platform: platform components, naming, and APIs remain free of Customer 360 assumptions so non-customer domains onboard through the registry workflow without platform code changes.

## Architectural principles

* **Single consumer class, two read interfaces.** Digital channels (web and mobile) and internal teams (Servicing, Operations, Fraud Risk) reach the platform through two interfaces: typed GraphQL (`POST /graphql`) or natural-language requests (`POST /query/v1/nl`). Each request carries an authenticated identity; an opaque customer ID identifies the subject and never confers access.
* **DataHub is the single source of truth for metadata.** Catalog facts, domains, data products, ownership, glossary, lineage, and registered versions of semantic artifacts live in DataHub.
* **The control-plane registry (PostgreSQL) is the system of record for authored contracts.** Data products, Ossie documents, overlays, bindings, edges, operations, and their change and approval workflow live in PostgreSQL. Git holds only platform code, never domain content.
* **Apache Ossie is the semantic interchange standard.** Semantic models, ontologies, and mappings follow [Apache Ossie](https://github.com/apache/ossie) (incubating; spec `0.3.0.dev0`), validated by the control plane's validation gates.
* **Derived stores are rebuildable projections.** Neptune, OpenSearch, ElastiCache, and S3 release bundles are derived from a pinned DataHub snapshot plus approved registry versions.
* **Control plane and query plane are strictly separated.** The control plane writes; the query service only reads the active release bundle and enforces live entitlements on every request. The query service never connects to DataHub or the registry per request.

## Building blocks

All actual business datasets live in the AWS data lake or Snowflake. AWS Glue Data Catalog remains the technical metastore for lake queries where applicable.

| Building block | Responsibility |
| ----- | ----- |
| Python FastAPI + Strawberry on EKS | Expose a typed GraphQL endpoint and a natural-language endpoint. Share the planner, authorization, execution, and response assembly components. Start with one API deployment and an independently deployed publishing worker. |
| DataHub | Single source of truth for metadata. Catalog physical assets and approved logical models, domains, product output ports, ownership, glossary, and lineage, and register approved Apache Ossie artifact versions. Feed a pinned metadata snapshot into the release pipeline. |
| Apache Ossie | Interchange standard for semantic models, ontologies, and ontology mappings. Authored through the control-plane API into the registry, validated by the control plane's validation gates with the Ossie validator and Python SDK, and registered in DataHub. Pin the spec version. |
| Control-plane registry (Amazon Aurora PostgreSQL) | System of record for data products, authored contracts (semantic models, ontology fragments, shapes, overlays, bindings, edges, operations), immutable approved versions, the change and approval workflow, releases, and the audit log. Written only by the control plane. The query service never connects to it. See [registry/README.md](registry/README.md) for the data model and lifecycle. |
| Control-plane API, workflow service, validation workers, and publishing worker on EKS | Expose the product, change, validation, approval, release, and audit APIs. Run validation in workers outside database transactions. Run the publishing worker with write identities that are separate from the query API's read-only identity. |
| Amazon Neptune Database | Use RDF + SPARQL as a derived projection of the Ossie ontology and mappings: canonical terms, relationships, and physical bindings. Use SHACL, generated from the ontology's constraints, as a publication validation step. Decide separately whether runtime customer-to-account links belong in an authoritative identity/product service or a governed graph projection. Compare RDF with an openCypher property graph if the firm primarily needs entity traversal and has no RDF requirement. |
| Amazon OpenSearch | Retrieve glossary entries, synonyms, product descriptions, and approved operation examples, including Ossie `ai_context` synonyms and examples. Filter discovery by policy and active release. Use keyword and vector retrieval as justified. Keep raw customer profiles and transactions out of the pilot index. |
| Amazon ElastiCache for Valkey | Use ElastiCache for Valkey or Redis OSS per firm standards. Cache versioned metadata and plans. Optionally serve precomputed customer aggregates in a separate governed keyspace or cluster. Retain a durable, rebuildable aggregate in the lake or Snowflake. |
| Enterprise LLM gateway | Convert a natural-language request into an approved operation and typed arguments using permitted metadata. Keep model calls outside the typed GraphQL path. Use synthetic or redacted identifiers in prompts where possible and keep customer rows out of the pilot model path. |
| Governed product sources | Read customer and product records from approved lake or Snowflake tables and views. Use Athena on Glue-cataloged tables where suitable. Obtain caller entitlements from enterprise policy. Pick one primary serving binding per product and permit fallback only to an approved equivalent. |

## Architecture views and diagrams

Block diagrams are hand-built SVGs under [diagrams/](diagrams) (free-form layout, pastel semantic coloring, two-line descriptive cards, orthogonal connectors with rounded corners). Sequence diagrams are inline Mermaid blocks.

### C4 L1 · System context

![C4 L1 system context](./diagrams/c4_l1_system_context.svg)

Consumers (Digital channels and internal teams) reach the platform through typed GraphQL or natural-language requests. Product owners change the platform only through the control-plane API and its approval workflow. DataHub is the single source of truth for metadata. Customer 360 is use case 1 on a domain-agnostic platform.

### C4 L2 · Containers and stores

![C4 L2 containers and stores](./diagrams/c4_l2_containers.svg)

### C4 L3 · Query service components

![C4 L3 query service components](./diagrams/c4_l3_query_service_components.svg)

### Deployment · EKS and managed-service boundaries

![Deployment view](./diagrams/deployment_eks_boundaries.svg)

Treat the placement and endpoint connectivity as a proposed topology. Specify the final VPC routing, workload identities, and allowed egress in the firm-specific design.

### Control plane · Apache Ossie validation gates

![Control-plane Ossie validation gates](./diagrams/control_plane_validation_gates.svg)

Every Ossie semantic model, ontology, and mapping passes a two-stage validation DAG—Stage A parallel per-artifact fan-out (with digest memoization) followed by a Stage B join barrier—on a frozen revision before approval requirements open. A failure at any gate returns the change to `IN_PROGRESS` with the validator report. After approval, immutable versions register in Postgres and side effects fan out via async outbox workers. See [Worker architecture and definitions](#worker-architecture-and-definitions) for the dedicated worker pool diagram and specifications.

### Customer 360 request · Sequence

```mermaid
%%{init: {'theme': 'base', 'themeVariables': { 'actorBkg': '#e3f3ee', 'actorBorder': '#4e8d7c', 'actorTextColor': '#134e4a', 'signalColor': '#4a4a4a', 'noteBkgColor': '#ecebff', 'noteBorderColor': '#6b63d6'}}}%%
sequenceDiagram
    participant C as Client
    participant A as Query API
    participant P as Policy & Identity
    participant M as Semantic Planning
    participant S as Governed Sources

    C->>A: Request customer profile & activity
    A->>P: Authenticate & resolve subject/scope
    P-->>A: Caller context & candidate entitlements
    opt Natural-language request
        A->>M: Resolve approved terms & propose op
        M-->>A: Typed candidate plan
    end
    A->>P: Authorize op, sections & fields
    P-->>A: Effective scope or denial
    alt Authorized
        A->>S: Read aggregate or run scoped SQL
        S-->>A: Permitted rows & source status
        A-->>C: Sections, freshness & trace ID
    else Denied
        A-->>C: Denial without product disclosure
    end
```

### Control-plane release · Sequence

```mermaid
%%{init: {'theme': 'base', 'themeVariables': { 'actorBkg': '#e3f3ee', 'actorBorder': '#4e8d7c', 'actorTextColor': '#134e4a', 'signalColor': '#4a4a4a', 'noteBkgColor': '#ecebff', 'noteBorderColor': '#6b63d6'}}}%%
sequenceDiagram
    participant O as Owner & Approver
    participant C as Control plane
    participant P as Publishing Worker
    participant S as Catalog & Stores
    participant M as Active Manifest

    O->>C: Submit change (Ossie models, ontology & mappings)
    C->>C: Freeze revision & validate Ossie documents (schema, SDK, portability)
    alt Ossie validation fails
        C-->>O: Return to IN_PROGRESS with validator report
    else Valid
        C->>O: Open approval requirements
        O->>C: Approve (bound to the revision)
        C->>C: Register immutable versions
        C->>S: Reconcile DataHub & pin snapshot
        C->>C: Compile OWL/RDF, SHACL, SDL & bindings
        C->>P: Package immutable release bundle
        P->>S: Stage graph & index versions
        P->>S: Verify staged versions
        P->>P: Verify resolver/schema compatibility
        alt Ready
            P->>M: CAS activate release (production needs release approval)
        else Verification failed
            P-->>C: Abort & report failure
        end
    end
```

## Hierarchical namespacing and cross-domain governance

Organizational ownership and semantic naming follow the bank's full hierarchy:

`Financial Bank -> LoB -> Sub-LoB -> Domain -> Data Product -> Logical Dataset -> Physical Dataset`

* **Canonical hierarchy and decoupled namespaces.** Separate four independent namespaces so organizational renames (such as a Sub-LoB restructuring or Data Product rename) never break existing references or public API contracts:
  1. **Catalog & Ownership Namespace** (`bank.lob.sub_lob.domain.product.logical.physical` / DataHub URNs).
  2. **Semantic / Ontology Namespace** (RDF IRIs, canonical business terms, and glossary hierarchies).
  3. **Query & Schema Namespace** (GraphQL types, fields, operations, and arguments, accounting for GraphQL's flat type namespace).
  4. **Access & Policy Namespace** (scopes, roles, business purposes, row/column policies, and classifications).
  See [NAMING_STANDARDS.md](NAMING_STANDARDS.md) for the stable ID prefixes and domain-code conventions.
* **Domain accountability and collision prevention.** Each accountable Domain and Data Product owner controls schema evolution, semantic definitions, entity grain, freshness SLAs, quality rules, and source-side masking/access policies. Enterprise ontology stewards govern shared concepts (`Party`/`Customer`, currency/FX conventions, business-date semantics). Prefixing, alias mappings, and versioned contracts prevent collisions when different domains define similar terms (`balance`, `status`, `account_id`, `posted_at`, `limit`).
* **Controlled cross-domain referencing and joins.** Cross-domain links (foreign/join keys, entity linkages, and composite views such as Customer 360) must be declared as **explicit, contract-governed relationships** rather than ad-hoc joins across raw tables. Cross-domain edges require approval from both owning product groups, with change notification and a deprecation window.
* **Per-domain isolation and trade-offs.** Multi-domain queries resolve entitlements **per domain and product** so access in one Sub-LoB or Domain never implies access in another, and failure or staleness in one domain remains isolated. Key architectural trade-offs to weigh per firm: deeply nested hierarchy names vs. concise consumer APIs; domain autonomy vs. cross-domain standardization; unified schema vs. domain-segmented schemas/federation.

## Customer identity and product contracts

* **Enterprise identity resolution.** Identify which customer master or identity service issues the enterprise party ID, and model the mapping from that ID to source-specific customer and account keys—covering effective dates, merged and split IDs, unresolved matches, and identity-data freshness.
* **Source and ownership matrix.** Maintain a source and ownership matrix across domains (profile, cards, mortgages, deposits, investments, transactions) mapped to `LoB -> Sub-LoB -> Domain` paths, capturing canonical fields, entity grain, authoritative interface, join keys, freshness, classification, entitlements, failure behavior, and domain owner.
* **Entity modeling and holder roles.** Distinguish a person or organization, an account or contract, a card instrument, a holding or position, and a transaction or ledger event. Model account relationships and roles (`OWNER`, `JOINT_OWNER`, `AUTHORIZED_USER`, borrower, `BENEFICIARY`) and define how relationship roles interact with caller permissions.
* **Temporal, currency, and snapshot semantics.** Specify date and timezone semantics, posted vs. pending activity, stable transaction IDs, deduplication, and amounts paired with currency (`Money`). Address joint accounts, duplicate events across domains, and investment positions with their own valuation timestamp. Treat stitched cross-domain views as sections with per-source timestamps unless source contracts guarantee a shared snapshot.

## Semantic standard: Apache Ossie

The platform uses [Apache Ossie](https://github.com/apache/ossie) (incubating; formerly Open Semantic Interchange, OSI) as the interchange format for semantic models, ontologies, and mappings. Pin the Ossie spec version (currently `0.3.0.dev0`), validator, and Python SDK versions. Because Ossie is incubating—query-interface layers 2 and 3 are drafts, and parser/converter support for standalone mapping documents is not yet available in the SDK—validate each capability against the pinned release before production commitment.

| Ossie document | What it carries | Platform use |
| ----- | ----- | ----- |
| Semantic model (`core-spec`) | Datasets with primary and unique keys, fields, relationships (`from`/`to` columns), metrics, `ai_context` (instructions, synonyms, examples) | The logical datasets of one data product: entity grain, keys, reusable metrics, and the synonyms and examples that feed OpenSearch |
| Ontology (`ontology/ontology.json`) | Concepts (`EntityType`, `ValueType`), `extends`, `identify_by`, relationships with multiplicities, `requires` constraints, `iri`, `prefixes` | Enterprise shared concepts (such as `Party` and `Money`) and domain concepts. Compiled to RDF/OWL classes and SHACL shapes for Neptune |
| Mapping (`ontology/mapping.json`) | `ontology_ref`, `semantic_model_ref`, `concept_mappings` with object and link mappings over model fields | The binding from logical fields to concepts. Compiled to Neptune binding edges and the typed query registry |

### Design rules for Ossie

* **One document per purpose.** Write one semantic model document per data product logical model, and exactly one mapping document per ontology and semantic model pair, as the Ossie spec requires. Ossie defines no way for one ontology to extend or import another, so keep shared and domain concepts in one governed ontology separated by IRI prefix per owning domain (e.g., `party`, `dep`, `txn`), assembled from per-product and enterprise fragments in the compiler. Record single vs. split ontology as an architectural decision once tooling is tested.
* **Cross-domain relationships are overlay edges, not Ossie relationships.** Ossie semantic models cannot reference one another. Declare each cross-domain link as an approved edge in the platform overlay (`cross_domain_edges.yaml`), naming both owners, the ontology link it realizes, generated GraphQL relation fields, and change/deprecation policy. Use Ossie `relationships` only between datasets within the same model.
* **Reify n-ary relationships for RDF.** A relationship with more than two roles, such as `Account.held_by` (account, customer, holder role), has no direct RDF property. The compiler emits a reified node (`dep:Holding`) and may add a shortcut property (`dep:heldBy`) keeping the Ossie IRI.
* **Stable identity.** Derive Ossie `name` values, concept names, and `iri` values from stable IDs rather than the `LoB / Sub-LoB / Domain / Data Product` path. Keep the DataHub URN to Ossie `name` crosswalk in the platform overlay so organizational renames never break public references.
* **Platform overlay for what Ossie does not carry.** Ossie does not model ownership, access policy, GraphQL naming, freshness, engine bindings, or timeouts. Keep these in a platform overlay contract referencing Ossie documents by `name` and version. Use `nonportable_extensions` only for registered vendor tokens, never as the source of truth for policy.
* **Portable expressions.** Keep field and metric SQL within the Ossie portable expression subset (`expression_language.md`). Review Snowflake and Athena bindings separately in the overlay.
* **Ontology to RDF and SHACL.** Ossie ontologies are not RDF. The platform owns the Ossie-to-OWL/RDF and SHACL compiler. Value sets and ranges in `requires` map directly to `sh:in` and `sh:minExclusive`; cross-entity rules (e.g., "an open account has a current owner" or "a transaction's currency equals its account's currency") are authored as SHACL-SPARQL constraints. Evaluate `apache/ossie-converters` and [`simardeep1792/ossie-owl-bridge`](https://github.com/simardeep1792/ossie-owl-bridge) before building custom compilation.
* **Contribute gaps upstream.** Raise missing capabilities with the Ossie working groups rather than forking the spec.

## Reference sample

The folder [reference_sample/](reference_sample/README.md) provides a synthetic, validated bank ("Dummy Bank") exercising every layer of this architecture. Every Ossie document passes the Apache Ossie validator, and [validate_sample.py](reference_sample/tools/validate_sample.py) validates the rest.

| Layer | Sample location | What it demonstrates |
| ----- | ----- | ----- |
| Hierarchy and stable IDs | `catalog/hierarchy.yaml` | `Bank > LoB > Sub-LoB > Domain > Data Product` with ID-based references and separate readable paths. Party is enterprise-shared; Deposits and Transactions sit in Consumer Banking |
| DataHub products | `catalog/data_products/` | DataHub-owned fields only: domain, assets, owners, terms, tags |
| Logical and physical datasets | `catalog/logical_datasets.yaml`, `catalog/physical_datasets.yaml` | Grain, keys, primary and approved-fallback bindings, source-native types, classifications |
| Ossie documents | `semantic/ossie/` | 3 semantic models, 1 ontology, 3 mappings |
| Platform overlay | `semantic/overlay/` | Ownership, GraphQL names and field exposure, masking, role-based policy, freshness, bindings, limits, aggregates, cross-domain edges, approved operations |
| GraphQL | `graphql/modules/` | One module per domain plus `platform`, `edges`, and `customer360`. Type prefixes `Party`, `Dep`, `Txn`. Cross-domain relations come from approved edges |
| RDF and SHACL | `rdf/` | OWL vocabulary from the ontology IRIs, reified `dep:Holding`, shapes per domain |
| Data and checks | `sample_data/`, `tools/validate_sample.py` | Synthetic CSVs, positive and seven negative SHACL cases, and cross-file consistency checks |
| Worked trace | [TRACE_POSTED_TRANSACTION_AMOUNT.md](reference_sample/docs/TRACE_POSTED_TRANSACTION_AMOUNT.md) | One field from DataHub URN to executed query, with an OpenSearch document and a scoped SPARQL lookup |

## DataHub onboarding and semantic generation

Onboarding and artifact generation run as a repeatable pipeline with scheduled reconciliation as the baseline and event-driven hooks as an option (confirmed against the firm's DataHub version and edition):

1. **Discover and register physical assets.** Run DataHub ingestion for Snowflake and lake catalogs/formats (Glue, Iceberg). Reuse ingested dataset URNs, platform instances, environments, schemas, and lineage. Reconcile duplicate representations of the same serving object. Product deployment pipelines create tables/views; catalog ingestion registers metadata.
2. **Create domains and data products as code.** Map `Bank -> LoB -> Sub-LoB -> Domain -> Data Product` onto DataHub Domains, sub-domains, and Data Products with stable IDs, owners, glossary terms, asset membership, and approved output-port dataset URNs. Define field-level metadata ownership so connector ingestion and product onboarding do not overwrite each other.
3. **Link logical datasets to physical outputs.** Express each data product's logical model as an Apache Ossie semantic model document and register its approved version in DataHub (via native DataHub Logical Models if supported, or registry references stored in DataHub metadata). Include grain, stable field IDs, physical bindings, types, units, keys, freshness, labels, and approved relationships. Flag missing bindings and schema drift for review.
4. **Map catalog domains to public GraphQL names.** Define an explicit mapping from stable `LoB / Sub-LoB / Domain / Data Product` IDs to root fields, prefixed GraphQL type names, and Strawberry modules. Separate catalog identity, GraphQL naming, RDF IRI namespaces, and authorization scope so catalog renames never silently alter public fields.
5. **Generate reviewable serving artifacts.** Pin the DataHub metadata snapshot, Ossie documents, and platform overlay. Validate every Ossie document before compilation. Compile GraphQL SDL, Strawberry bindings, resolver-to-operation mappings, RDF/OWL classes and relationships, SHACL shapes, OpenSearch documents from `ai_context`, and a typed query registry. Diff the GraphQL schema, validate SHACL and bindings, and exercise generated resolvers before promotion.
6. **Stage and activate a versioned release.** Stage compatible versions in Neptune and OpenSearch, deploy or preload compatible GraphQL schema/resolver code before activating the manifest, and handle old and new pods safely during rollout. Make sync idempotent and detect additions, drift, and deletions.

## Control plane

### Registries and change workflow

All authored contracts—product definitions, Ossie semantic models, ontology fragments, mappings, overlays, bindings, extra SHACL shapes, cross-domain edges, approved operations, and test fixtures—live in the PostgreSQL control-plane registry as immutable, digest-addressed versions. See [registry/README.md](registry/README.md) and [END_TO_END_FLOW.md](END_TO_END_FLOW.md) for the full state machine and sunny-day walkthrough.

* **Lifecycle:** `DRAFT` → `IN_PROGRESS` → `SUBMITTED` → `APPROVAL_PENDING` → `APPROVED` → `PUBLISHED`, with `CHANGES_REQUESTED`, `REJECTED`, `CANCELLED`, and `SUPERSEDED` as side paths.
* **Revisions and approvals:** Owners edit a working copy and can run validation gates as a dry run at any time. Submitting freezes an immutable revision and runs the gates; a failure returns the change to `IN_PROGRESS` with the report. Approval requirements are derived from data-driven rules (product owner, domain owner for a new product, ontology steward for shared concepts, target owner for a cross-domain edge, security for policy or PII changes), bind to the frozen revision, and enforce separation of duties (the submitter cannot approve).
* **Release and promotion:** Approval registers immutable versions and never writes to Neptune, OpenSearch, or ElastiCache. A release pins a DataHub snapshot plus approved versions, compiles a deterministic bundle in S3 with checksums and manifest, stages versioned Neptune graphs and OpenSearch indexes, verifies compatibility, and activates via compare-and-set (`activate_release`). Production activation requires release-manager approval.
* **Recovery and runtime safety:** Every registered version is exported to an S3 object-lock bucket so releases can be rebuilt without the database. Prior releases are retained for rollback. Distinguish release-pinned policy configuration from live caller entitlements and emergency revocation, which are evaluated on every request—even for cached plans.

### Ossie validation gates

Validation workers run these gates in order on demand (dry run on working copy) and on every submitted revision. A failure at any gate blocks approval and returns the change to `IN_PROGRESS`. Each report is archived with the revision and release.

| Gate | Check | Example command or tool |
| ----- | ----- | ----- |
| 1. Schema and semantic validation | Validate every semantic model, ontology, and mapping document against its Ossie schema. The worker writes artifacts to a temporary folder in the Ossie layout first | `uv run validation/validate.py models/*.yaml`<br/>`uv run validation/validate.py ontologies/*.yaml --schema ontology/ontology.json`<br/>`uv run validation/validate.py mappings/*.yaml --schema ontology/mapping.json` |
| 2. SDK round trip | Load each semantic model and ontology with `OssieSemanticModel.from_ossie_yaml` or `OssieOntologyModel.from_ossie_yaml` (rejects duplicate keys), re-serialize, and compare. Rely on gate 1 for standalone mappings until SDK support lands | Ossie Python SDK |
| 3. Portability report | Produce the portability report and require approval for any `nonportable_extensions` entry | `validate.py <model> --report` |
| 4. Compliance fixtures | Run the Ossie expression and, if adopted, query compliance cases against the platform's execution path | `compliance/` suite |
| 5. Cross-document checks | Mapping `ontology_ref` and `semantic_model_ref` resolve, one mapping per pair, ontology IRIs declared in RDF vocabulary, no cross-domain IRI/prefix collisions, edges name both owners and resolve to real fields and GraphQL types, overlay hierarchy IDs match registry, and public fields map to Ossie fields and physical columns | Platform validation worker ([validate_sample.py](reference_sample/tools/validate_sample.py) starting point) |
| 6. Compile and verify | Generate OWL/RDF and SHACL, compose GraphQL modules into one schema, validate approved example operations, validate synthetic data against shapes, and confirm known-bad data is rejected | Platform compiler, `graphql-core`, `pyshacl` |
| 7. Platform gates | Referenced DataHub URNs and columns exist in the pinned snapshot, ownership and classification are present, bindings resolve, policy regression tests pass, and GraphQL schema diff has no unapproved breaking change | Platform validation worker |
| 8. Approvals | Evaluate approval rules (product owner, domain owner, enterprise ontology steward, target edge owner, security). Decisions bind to the frozen revision and enforce separation of duties | Control-plane API and registry |

Fail closed if the validator or SDK version in the validation workers differs from the pinned version.

## API surface

Two separate API families run as separate deployments with separate IAM identities: the control plane writes; the query API only reads the active release.

### Control-plane API (internal REST / OpenAPI)

Callers are the authoring UI, domain owners, approvers, release automation, and operators. Every write accepts an `Idempotency-Key` (or content digest), checks optimistic-concurrency `row_version`, and returns a trace ID.

| Capability | Endpoint | Purpose | Caller |
| ----- | ----- | ----- | ----- |
| Products | `POST /control/v1/products`<br/>`GET /control/v1/products/{id}` | Create a product under a domain and read it with its current approved artifacts | Owners |
| Change authoring | `GET /control/v1/datahub/datasets`<br/>`POST /control/v1/changes`<br/>`POST /control/v1/changes/{id}:scaffold`<br/>`PUT /control/v1/changes/{id}/items/{artifact}`<br/>`GET /control/v1/changes/{id}` | Browse DataHub datasets from the pinned snapshot, create a change, scaffold starter artifacts, save working-copy items, and return diff against current version. Generated artifacts (RDF, base SHACL, SDL, OpenSearch docs) are not authored | Owners |
| Validate | `POST /control/v1/changes/{id}/validations` | Dry-run Ossie and platform gates on the working copy; return per-gate report | Owners |
| Submit and withdraw | `POST /control/v1/changes/{id}:submit`<br/>`:withdraw`<br/>`:cancel` | Freeze a revision and run gates, withdraw back to `IN_PROGRESS`, or cancel with a reason | Owners |
| Approval | `GET /control/v1/approvals/pending`<br/>`POST /control/v1/changes/{id}/requirements/{rid}/decisions` | List open requirements and record approve, reject, or request-changes decisions bound to the revision | Approvers |
| Registry | `GET /control/v1/{kind}/{name}[/versions/{version}]` | Read immutable, digest-addressed versions (`semantic-models`, `ontologies`, `mappings`, `overlays`, `operations`, `edges`, `shapes`). Created only by approval | Owners, release automation |
| DataHub snapshot | `POST /control/v1/datahub/reconciliations`<br/>`GET /control/v1/datahub/snapshots/{digest}` | Reconcile DataHub, pin a snapshot digest, and write registered artifact versions back | Scheduler, release automation |
| Release | `POST /control/v1/releases`<br/>`GET /control/v1/releases/{id}`<br/>`GET /control/v1/releases?env=` | Create a candidate release from a snapshot digest and approved versions; list releases per environment | Release managers |
| Release lifecycle | `POST /control/v1/releases/{id}:stage`<br/>`:verify`<br/>`:approve`<br/>`:activate`<br/>`:rollback` | Stage Neptune and OpenSearch versions, verify compatibility, record production approval, activate with compare-and-set (`expectedActiveReleaseId`), and roll back | Publisher worker, release managers |
| Active manifest | `GET /control/v1/manifest/active?env=` | Read the single active manifest pointer with checksums | Query API, operators |
| Evaluation | `POST /control/v1/evaluations`<br/>`GET /control/v1/evaluations/{id}` | Run policy-regression and golden-query fixtures against a candidate release | Release automation |
| Audit | `GET /control/v1/audit/traces/{traceId}`<br/>`GET /control/v1/audit/changes/{id}` | Resolve the release, policy decision, and source executions behind a response, and full change transition history | Security, operations |
| Health | `GET /healthz`, `GET /readyz` | Liveness and readiness | Platform |

### Data-plane APIs (query service, read-only)

| Interface | Endpoint | Purpose |
| ----- | ----- | ----- |
| Typed GraphQL | `POST /graphql` | Deterministic reads and release-scoped catalog discovery. Introspection and schema exposure are filtered by caller scope. No mutations or subscriptions |
| Natural language | `POST /query/v1/nl` | Resolve a natural-language request to an approved operation and typed arguments and execute it. `planOnly=true` returns the typed plan and required scopes without reading data |
| Release info | `GET /query/v1/release` | Report the active release ID and schema version for the caller's environment |

### GraphQL schema composition

The schema is composed from modules: a domain-agnostic `platform` module, one module per domain, an `edges` module generated from approved overlay edges, and use-case compositions such as `customer360`. Discovery fields read the active release only. Return a section only when the caller is entitled to it so absence does not disclose a restricted product. See full modules in [reference_sample/graphql/modules/](reference_sample/graphql/modules).

```graphql
# platform module: release-scoped discovery, no source reads
type Query {
  release: ReleaseInfo!
  domains(parent: ID): [DomainNode!]!
  dataProducts(domain: ID!, first: Int = 25, after: String): DataProductConnection!
  concepts(search: String, first: Int = 25, after: String): ConceptConnection!
  explain(operationId: ID!, args: JSON): PlanExplanation!   # required scopes and engine, no source reads
}

# domain modules (party, deposits, transactions)
extend type Query {
  customer(customerId: ID!): PartyCustomer
  depositAccount(accountId: ID!): DepAccount
  postedTransactions(accountId: ID!, window: DateRange, direction: TransactionDirection, first: Int = 50, after: String): TxnTransactionConnection!
}

# edges module: each field belongs to an approved cross-domain edge
extend type DepAccountHolder { customer: PartyCustomer! }
extend type PartyCustomer { depositAccounts(roles: [HolderRole!], status: [AccountStatus!] = [OPEN], first: Int = 50, after: String): DepAccountHolderConnection! }
extend type TxnTransaction { account: DepAccount! }
extend type DepAccount {
  transactions(window: DateRange, direction: TransactionDirection, first: Int = 50, after: String): TxnTransactionConnection!
  postedActivity30d: [TxnActivitySummary!]!   # served from the account-grain aggregate
}

# customer360 module: use case 1 composes the products; later phases add cards, mortgages, and investments
extend type Query { customer360(customerId: ID!, sections: [Customer360Section!], window: DateRange): Customer360 }
enum Customer360Section { PROFILE DEPOSITS TRANSACTIONS }
type Customer360 {
  customerId: ID!
  traceId: ID!
  profile: ProfileSection
  deposits: DepositsSection
  transactions(first: Int = 50, after: String): TransactionsSection
}

# shared: amounts carry their currency, sections carry their own freshness
type Money { amount: Decimal!, currency: CurrencyCode! }
type SectionMeta { state: SectionState!, asOf: DateTime, releaseId: ID! }
enum SectionState { AVAILABLE STALE UNAVAILABLE }
```

Later phases may add a `semanticQuery` field for Ossie wide-table queries restricted to approved metrics and dimensions. Enforce query depth limits, cost limits, and a persisted-operation policy on `/graphql`.

## Data plane and query execution

* **Approved operations and parameterized execution.** Every execution binds an approved operation ID and parameterized SQL or fixed, explicitly scoped SPARQL templates—never free-form generated SQL. In the NL path, the LLM proposes an intent and typed arguments; deterministic validation and authorization always run before execution.
* **Server-derived scope propagation.** Caller context (authenticated identity, customer IDs, holder roles, business purpose, LoB/tenant) is derived on the server and never accepted from request arguments. Mandatory row and field restrictions are pushed to the strongest supported source boundary (Snowflake row access policies/views, Athena/Lake Formation data filtering, Neptune named-graph scoping).
* **Resilience and bounded fan-out.** Execute multi-domain sections in parallel with bounded concurrency, batching, per-source deadlines, cancellation, circuit breaking, and stable keyset pagination for high-volume activity. Treat authorization and required identity failures as fail-closed; isolate optional section failures (`UNAVAILABLE`) or staleness (`STALE`) without disclosing restricted products.
* **Execution strategy.** Compare live fan-out, a governed materialized Customer 360 read model, and a hybrid approach; start with live fan-out plus measured account-grain aggregates, and move to a materialized read model only when measured latency, load, freshness, or reliability targets require it.

## Worker architecture and definitions

Asynchronous background work is isolated into **six dedicated EKS worker pools**—five in the control plane (`semantic-control-plane`) and one separate batch cache writer (`semantic-aggregate-refresh`). Each worker pool runs as its own Kubernetes Deployment/Job with its own least-privilege **IRSA IAM role**, scaling trigger, retry policy, and dead-letter queue (DLQ). Synchronous read requests on the query plane never use background queues; they use bounded in-process `asyncio` concurrency and batching.

### Worker pools · Triggers, IRSA boundaries, and outputs

![Worker pools and fan-out](./diagrams/worker_pools_fanout.svg)

### Worker definition catalog

| # | Worker pool | Repository | Trigger & queue | Fan-out & autoscaling | Idempotency & failure / DLQ | IRSA IAM boundary |
| ----- | ----- | ----- | ----- | ----- | ----- | ----- |
| 1 | **Validation worker pool** (`validation-worker`) | `semantic-control-plane` | `validation_run` (`FOR UPDATE SKIP LOCKED`) or SQS queue populated on dry-run / `:submit` | Stage A fans out per changed artifact (skipping cached `(digest, tool_versions)` pairs); Stage B barrier runs cross-doc, `artifact_dependency` dependents, compile & SHACL. Autoscaled with **KEDA** on queue depth | Idempotent per `(revision_id, gate)` unique index. Gate failures write a report and move the change to `IN_PROGRESS`; infrastructure crashes retry up to 3x then route to DLQ + `ERROR` status | Read `change_item` / `change_revision_item` & DataHub snapshot; write `validation_run` only |
| 2 | **Outbox worker pool** (`outbox-worker`) | `semantic-control-plane` | Postgres transactional outbox emitted atomically when immutable versions register → EventBridge / SQS | Independent consumers fan out **S3 object-lock export**, **DataHub write-back**, **notifications**, and optional **Git audit mirror** concurrently | Keyed by `artifact_version.digest` (content-addressed). Exponential backoff retries + SQS DLQ + alert on poison messages; DataHub outages never block approval | Write S3 object-lock bucket, DataHub version API, SNS/SES notifications |
| 3 | **Compiler worker pool** (`compiler-worker`) | `semantic-control-plane` | AWS Step Functions Release DAG (`Map` state on candidate release creation) | **Map:** compiles changed products' GraphQL SDL modules, OpenSearch docs, query registry, and partial RDF/SHACL in parallel, reusing cached fragments in S3 by content digest for unchanged products. **Reduce:** single deterministic assembly of unified ontology, composed SDL, edge index, and signed manifest | Deterministic: identical `(snapshot_digest, version_digests, tool_versions)` produce a byte-identical bundle. Step Functions retries transient failures before marking release `FAILED` | Read approved `artifact_version` rows & pinned snapshot; write S3 release-bundles bucket |
| 4 | **Publisher & pre-warm pool** (`publisher-worker`) | `semantic-control-plane` | Step Functions Release DAG (`:stage`, `:verify`, `:activate`, `:rollback`) | Stages Neptune named graph (**Neptune Bulk Loader** from S3) and OpenSearch bulk index in parallel; runs SHACL, resolver compat, golden-query, and policy verification in parallel. Post-CAS activation fans out pod hot-swap notifications and ElastiCache metadata/plan pre-warming | Versioned graph URI and index name per `release_id` make staging and retries idempotent; `activate_release` uses compare-and-set on `environment`. Failed verification aborts without touching the active release | Write staged Neptune/OpenSearch versions, S3 active manifest, `release`/`environment` status, ElastiCache plan pre-warm |
| 5 | **DataHub sync workers** (`datahub-sync`) | `semantic-control-plane` | EventBridge schedule (baseline) or optional DataHub change hooks | Sharded by **platform** (Snowflake vs. Glue/Iceberg) and **domain**; emits a pinned snapshot digest once all shards complete | Idempotent snapshot digest per reconciliation run; per-shard retry with partial-failure alert (never publishes an incomplete snapshot) | Read DataHub APIs; write snapshot metadata in registry |
| 6 | **Aggregate refresh workers** (`aggregate-refresh`) | `semantic-aggregate-refresh` | EventBridge schedule (e.g., 5–15 min incremental cadence + scheduled reconciliation) | Sharded along physical table hash buckets (e.g., Iceberg `bucket(32, account_id)`) writing account-grain 30d totals via Valkey/Redis pipelining; paired with sharded reconciliation workers | Out-of-order watermark guard (`incoming_watermark >= cached_watermark`) + TTL + versioned cache key. Failed shard leaves prior entry within `stale_limit` and alerts | Read Snowflake/Athena durable aggregates; write ElastiCache aggregate keyspace **only** (no registry or release access) |

### How a worker is defined (runtime contract)

Every worker pool implements the same four-part contract:

1. **Declarative workload spec:** A Kubernetes `Deployment` (or `Job` / Step Functions task) bound to a dedicated `ServiceAccount` carrying its least-privilege IRSA role, CPU/memory limits, and a pinned container digest (plus pinned Ossie/validator versions for `validation-worker` and `compiler-worker`).
2. **Autoscaling & concurrency bounds:** A KEDA `ScaledObject` (or Step Functions `MaxConcurrency`) scaling from `minReplicaCount` to `maxReplicaCount` based on SQS/Postgres queue lag while capping downstream pressure on Aurora, DataHub, Neptune, and OpenSearch.
3. **Lease, idempotency, and DLQ:** Every unit of work carries a deterministic idempotency key (e.g., `revision_id:gate`, `artifact_version.digest`, or `release_id:store`), extends its visibility lease via heartbeat during long runs, and routes unrecoverable failures to a dead-letter queue after bounded retries.
4. **Structured telemetry:** Every worker emits `trace_id`, `worker_pool`, `idempotency_key`, `tool_versions`, duration, and redacted error summaries to centralized logs and metrics.

Illustrative definition for `validation-worker` (Kubernetes `Deployment` + KEDA `ScaledObject`):

```yaml
# 1. Worker deployment with dedicated IRSA identity & pinned Ossie toolchain
apiVersion: apps/v1
kind: Deployment
metadata:
  name: validation-worker
  namespace: semantic-control-plane
spec:
  template:
    spec:
      serviceAccountName: sa-validation-worker   # IRSA: read revisions, write validation_run only
      containers:
        - name: worker
          image: <ecr>/semantic-control-plane/validation-worker:<immutable-digest>
          env:
            - name: WORKER_POOL
              value: "validation-worker"
            - name: OSSIE_SPEC_VERSION
              value: "0.3.0.dev0"                # fail closed if runtime SDK/validator mismatches
            - name: MAX_CONCURRENT_GATES_PER_POD
              value: "4"
            - name: LEASE_TIMEOUT_SECONDS
              value: "180"
            - name: MAX_RETRIES
              value: "3"
          resources:
            requests: { cpu: "500m", memory: "1Gi" }
            limits:   { cpu: "2",    memory: "4Gi" }
---
# 2. Event-driven autoscaling from validation queue depth (scales down to 1 when idle)
apiVersion: keda.sh/v1alpha1
kind: ScaledObject
metadata:
  name: validation-worker-scaler
  namespace: semantic-control-plane
spec:
  scaleTargetRef:
    name: validation-worker
  minReplicaCount: 1
  maxReplicaCount: 20
  cooldownPeriod: 120
  triggers:
    - type: aws-sqs-queue
      metadata:
        queueURL: https://sqs.<region>.amazonaws.com/<acct>/semantic-validation-gates
        queueLength: "4"                         # 1 pod per 4 queued gate tasks
        identityOwner: operator
```

### Validation and release fan-out DAGs

```mermaid
flowchart LR
    subgraph VAL["Validation DAG (per submitted revision)"]
        direction LR
        S1["Stage A: Per-artifact fan-out<br/>(Ossie schema, SDK, portability,<br/>compliance, DataHub URN checks)"]
        S2["Stage B: Join barrier<br/>(Cross-doc, dependents,<br/>compile, SHACL, diff)"]
        S1 --> S2
    end

    subgraph REL["Release & Publish DAG"]
        direction LR
        CM["Map: Compile changed<br/>products in parallel<br/>(reuse cached digests)"]
        CR["Reduce: Assemble ontology,<br/>SDL, manifest in S3"]
        ST["Parallel stage:<br/>Neptune Bulk Loader +<br/>OpenSearch bulk index"]
        VF["Parallel verify:<br/>SHACL, SDL compat,<br/>golden & policy suites"]
        AC["Atomic CAS<br/>activate_release"]
        PW["Post-activate fan-out:<br/>Pod notify + cache pre-warm"]
        CM --> CR --> ST --> VF --> AC --> PW
    end
```

### Query-plane concurrency (in-process, no queues)

* **Parallel section fan-out (`customer360`):** After authenticating and deriving caller entitlements, fan out permitted domain sections (`profile`, `deposits`, `cards`, `mortgages`, `investments`, `transactions`) concurrently with Python `asyncio.gather`, per-source deadlines, semaphores (`max_concurrency`), and circuit breakers.
* **Parallel NL pre-flight (`/query/v1/nl`):** Run entitlement/scope resolution and OpenSearch candidate retrieval (keyword + vector) concurrently before calling the enterprise LLM gateway.
* **Request-scoped batching (`DataLoader`):** Use Strawberry `DataLoader` to batch repeated nested edge lookups (`DepAccount.postedActivity30d`, `TxnTransaction.account`) within a single GraphQL request.

### Where not to fan out

* **Do not fan out per-account Athena queries.** Athena has high per-query startup latency and low concurrent-query quotas. Batch permitted `account_id`s into a single parameterized query using an array predicate rather than issuing one query per account.
* **Never speculatively read data before authorization.** Always derive caller scope and authorize sections/fields (fail closed) before firing source SQL or aggregate cache lookups.
* **Keep activation and final assembly single-writer.** `activate_release` (compare-and-set on `environment`) and final ontology/SDL manifest assembly must execute as single deterministic steps.

## Storage ownership, projections, and workload identities

### What is stored where, and when

| Store | Content | Written by | When | Role |
| ----- | ----- | ----- | ----- | ----- |
| Aurora PostgreSQL registry | Products, change workflow, immutable artifact versions, approvals, releases, audit | Control-plane API and workflow service | Throughout authoring and release | System of record for contracts |
| S3 object-lock export | Copy of each registered version | Workflow service | After registration | Recovery path independent of the database |
| DataHub | Catalog facts and registered artifact versions | `datahub-sync` | After registration and on reconciliation | Metadata source of truth |
| S3 release bundles and manifest | Compiled artifacts, checksums, and active manifest pointer | Publisher | Release build and activation | What the query service loads |
| Neptune | RDF/OWL graph and SHACL-validated bindings | Publisher | Stage (versioned graph) | Derived. Rebuildable |
| OpenSearch | Terms, synonyms, field and operation documents (release-tagged) | Publisher | Stage (versioned index) | Derived. Rebuildable |
| ElastiCache plans and metadata | Release-keyed plan and term cache | Query service on demand (optionally pre-warmed after activation) | After activation | Disposable. Never a source of truth |
| ElastiCache aggregates | Customer/account aggregates | `aggregate-refresh` | On the refresh schedule | Separate keyspace, not release metadata |

### Metadata projections and caching rules

* **Neptune and OpenSearch.** OpenSearch retrieves candidate glossary terms, synonyms, and descriptions filtered by active release and permitted domain scopes. Neptune traverses approved RDF relationships from business term to logical entity, approved cross-domain edge or operation, and physical binding. Keep metadata traversal strictly separate from SQL execution on business data.
* **ElastiCache metadata and plans.** Key all entries by release ID (and applicable scope) so activation or rollback never serves stale entries. Re-authorize every request before data access, including requests hitting a cached plan.
* **ElastiCache aggregates.** Populated by a separate `aggregate-refresh` writer from durable lake/Snowflake aggregates (e.g., posted 30-day transaction totals at `(account_id, currency)` grain) with watermark, as-of timestamp, version, TTL, stale limits, out-of-order protection, and scheduled reconciliation. Authorize before lookup or fallback, protect identifiers in cache keys, handle revocation/deletion, and prefer account-grain aggregates over customer-wide totals so restricted accounts are never leaked to callers authorized for a subset.
* **AWS data lake and Snowflake.** Compare source-local SQL, bounded fan-out, and materialization for cross-source reads. Document the execution identity seen by Lake Formation and Snowflake and how caller scope survives a shared service role. Keep primary (Athena/Iceberg) and approved fallback (Snowflake view) bindings separately reviewed for semantic equivalence.

### Workload and identity map

| Workload | Runs on | Writes | Reads | IAM |
| ----- | ----- | ----- | ----- | ----- |
| Query API | EKS | Nothing in stores. Audit and metrics only | Active manifest and release bundle, Neptune, OpenSearch, plan cache, aggregate cache, Athena, Snowflake, enterprise policy and LLM gateway | Read-only role |
| Control-plane API and workflow service | EKS | Registry database (Aurora PostgreSQL), S3 object-lock export, DataHub write-back | DataHub, registry | Registry read-write role |
| Validation worker | EKS | Validation results in the registry | Registry (working copy and revision items) | Registry role limited to validation tables |
| Publisher worker | EKS | Neptune, OpenSearch (staged versions), S3 bundles and active manifest, release status in registry | Registry (approved versions), release bundles | Stage and activate role |
| Aggregate refresh | EKS or scheduled job | Aggregate cache keyspace | Lake or Snowflake durable aggregates | Cache write role |
| CI/CD | Pipeline runner | Platform images and infrastructure | Platform repository | Pipeline role, no runtime or registry access |

## Security, operations, and verification

* **Network, secrets, and PII.** Enforce private VPC endpoints/PrivateLink, KMS encryption, and workload identity boundaries (IRSA per workload). Keep raw customer rows out of OpenSearch indexes and pilot LLM prompts; apply redaction to prompts, traces, logs, and audit records. Ensure errors, empty results, and logs never reveal inaccessible products or records.
* **Observability and auditability.** Every request carries a `traceId` resolving to the active release ID, policy decision, and source executions. Every control-plane state transition writes to the append-only audit log.
* **Verification targets.** Measure operation/filter selection accuracy, aggregate reconciliation, policy enforcement, p95 latency, source availability, freshness, and cost per request. Include regression tests for joint ownership, account relationship changes, cross-domain permission boundaries, revocation with cached plans, source timeouts, mismatched publication versions, prompt injection, and cache isolation.

## Official references

Verify firm-specific versions, editions, and capabilities against these references:

* [DataHub ingestion SDK and connectors](https://github.com/datahub-project/datahub/tree/master/metadata-ingestion)
* [DataHub Data Products and YAML specification](https://docs.datahub.com/docs/dataproducts)
* [DataHub Logical Models](https://docs.datahub.com/docs/features/feature-guides/logical-models/overview)
* [Athena queries on Apache Iceberg](https://docs.aws.amazon.com/athena/latest/ug/querying-iceberg-table-data.html)
* [Neptune SPARQL behavior and named graphs](https://docs.aws.amazon.com/neptune/latest/userguide/feature-sparql-compliance.html)
* [AWS Lake Formation data filtering](https://docs.aws.amazon.com/lake-formation/latest/dg/data-filtering.html)
* [Snowflake row access policies](https://docs.snowflake.com/en/user-guide/security-row-intro)
* [W3C SHACL](https://www.w3.org/TR/shacl/)
* [Apache Ossie repository](https://github.com/apache/ossie)
* [Ossie core metadata specification](https://github.com/apache/ossie/blob/main/core-spec/spec.md)
* [Ossie ontology specification](https://github.com/apache/ossie/blob/main/ontology/ontology.md)
* [Ossie validator](https://github.com/apache/ossie/blob/main/validation/README.md)
* [Ossie converters](https://github.com/apache/ossie-converters)
* Reference sample: [reference_sample/README.md](./reference_sample/README.md)
