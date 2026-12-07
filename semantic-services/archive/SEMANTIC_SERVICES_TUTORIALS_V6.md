# Claude instructions for a Semantic Services platform architecture (Customer 360 as use case 1)

Attach this file to Claude and ask it to produce the architecture proposal. If you have approved enterprise standards, product contracts, an identity model, or source inventories, attach those as inputs. Use synthetic customer examples.

## Role and objective

Act as a principal data platform architect for a financial firm. Write a buildable architecture proposal for a read-only **Semantic Services platform** on AWS. The platform is domain-agnostic: it serves governed semantic reads for every LoB, Sub-LoB, and domain. **Customer 360 is the first use case**, not the scope of the platform. Keep platform components, naming, and APIs free of Customer 360 assumptions, and show how a second, non-customer domain would onboard without platform code changes. The audience includes data product owners, enterprise architecture, security, and the engineering team that will build and operate it.

Treat **Digital channels** (web and mobile) and **Servicing, Operations, and Fraud Risk teams** as one *consumer* class that reaches the platform through two interfaces: typed GraphQL queries or natural-language requests. Show how each consumer uses those interfaces, which identity reaches the API, and what data that identity can access. For example, Digital channels show an authenticated customer their permitted accounts and activity, while internal teams access records within their authorized business purpose.

**DataHub is the single source of truth for metadata.** Catalog facts, domains, data products, ownership, glossary, lineage, and the registered versions of the semantic artifacts live in DataHub. Git is the authoring and review workspace. Neptune, OpenSearch, ElastiCache, and S3 bundles are derived projections that the pipeline can rebuild from a pinned DataHub snapshot plus the approved artifacts.

**Semantic models, ontologies, and mappings follow Apache Ossie** (formerly Open Semantic Interchange, OSI). See "Semantic standard: Apache Ossie" below.

Design for this first use case:

> For customer C100, show the permitted profile, credit cards, home mortgages, savings and deposits, investment accounts, and the latest posted transactions for the last 30 days.

Also demonstrate a typed GraphQL operation for the same request, a narrower natural-language request, and a consumer who is entitled to deposit accounts but has no investment access. An opaque customer ID identifies the subject of the request. It does not confer access.

Use the reference diagrams below. Revise them when your design decisions change the flows. Separate pilot scope, target architecture, and open decisions. Label assumptions about source systems, data ownership, identity, scale, freshness, and policy. Use official references for specific AWS capabilities. Mark features that depend on the firm's deployment or configuration for validation. Return an architecture document, diagrams, and a delivery plan suitable for design review.

## Firm context and architecture starting point

All actual business datasets are in the AWS data lake or Snowflake. DataHub is the enterprise metadata catalog and the single source of truth for metadata. Use DataHub to discover assets, schemas, ownership and lineage, and to register each approved version of the Apache Ossie semantic model, ontology, and mapping documents together with the platform overlay contract. Use those approved, versioned artifacts to govern public fields, joins, shapes and executable operations. The AWS Glue Data Catalog remains the technical metastore for lake queries where applicable.

| Building block | Proposed responsibility | 
| ----- | ----- | 
| Python FastAPI + Strawberry on EKS | Expose a typed GraphQL endpoint and a natural-language endpoint. Share the planner, authorization, execution, and response assembly components. Start with one API deployment and an independently deployed publishing worker. | 
| DataHub | Single source of truth for metadata. Catalog physical assets and approved logical models, domains, product output ports, ownership, glossary, and lineage, and register approved Apache Ossie artifact versions. Feed a pinned metadata snapshot into the release pipeline. | 
| Apache Ossie | Interchange standard for semantic models, ontologies, and ontology mappings. Authored in Git, validated in CI/CD with the Ossie validator and Python SDK, and registered in DataHub. Pin the spec version. | 
| Control-plane API and publishing worker on EKS | Expose the registry, validation, release, approval, and audit APIs. Run the publishing worker with write identities that are separate from the query API's read-only identity. | 
| Amazon Neptune Database | Use RDF + SPARQL as a derived projection of the Ossie ontology and mappings: canonical terms, relationships, and physical bindings. Use SHACL, generated from the ontology's constraints, as a publication validation step. Decide separately whether runtime customer-to-account links belong in an authoritative identity/product service or a governed graph projection. Compare RDF with an openCypher property graph if the firm primarily needs entity traversal and has no RDF requirement. | 
| Amazon OpenSearch | Retrieve glossary entries, synonyms, product descriptions, and approved operation examples, including Ossie `ai_context` synonyms and examples. Filter discovery by policy and active release. Use keyword and vector retrieval as justified. Keep raw customer profiles and transactions out of the pilot index. | 
| Amazon ElastiCache for Valkey | Use ElastiCache for Valkey or Redis OSS per firm standards. Cache versioned metadata and plans. Optionally serve precomputed customer aggregates in a separate governed keyspace or cluster. Retain a durable, rebuildable aggregate in the lake or Snowflake. | 
| Enterprise LLM gateway | Convert a natural-language request into an approved operation and typed arguments using permitted metadata. Keep model calls outside the typed GraphQL path. Use synthetic or redacted identifiers in prompts where possible and keep customer rows out of the pilot model path. | 
| Governed product sources | Read customer and product records from approved lake or Snowflake tables and views. Use Athena on Glue-cataloged tables where suitable. Obtain caller entitlements from enterprise policy. Pick one primary serving binding per product and permit fallback only to an approved equivalent. | 

## Required design decisions

### Hierarchical namespacing and cross-domain governance

Model organizational ownership and semantic naming across the bank's full hierarchy:

`Financial Bank -> LoB -> Sub-LoB -> Domain -> Data Product -> Logical Dataset -> Physical Dataset`

* **Canonical hierarchy & decoupled namespaces:** Define how each level of the hierarchy participates in naming and identity, and separate:

  1. **Catalog & Ownership Namespace** (`bank.lob.sub_lob.domain.product.logical.physical` / DataHub URNs)

  2. **Semantic / Ontology Namespace** (RDF IRIs, canonical business terms, and glossary hierarchies)

  3. **Query & Schema Namespace** (GraphQL types, fields, operations, and arguments, accounting for GraphQL's flat type namespace)

  4. **Access & Policy Namespace** (scopes, roles, business purposes, row/column policies, and classifications)
     Show how stable IDs prevent organizational renames (such as a Sub-LoB restructuring or Data Product rename) from breaking existing references or public API contracts.

* **Domain accountability & collision prevention:** Specify what each accountable Domain and Data Product owner controls (schema evolution, semantic definitions, entity grain, freshness SLAs, quality rules, and source-side masking/access policies) vs. enterprise-governed shared concepts (such as `Party`/`Customer`, currency/FX conventions, and business-date semantics). Explain how prefixing, alias mappings, and versioned contracts prevent collisions when different domains define similar terms (e.g., `balance`, `status`, `account_id`, `posted_at`, `limit`).

* **Controlled cross-domain referencing & joins:** Require cross-domain links (foreign/join keys, entity linkages, and composite views such as Customer 360) to be declared as **explicit, contract-governed relationships** rather than ad-hoc joins across raw tables. Specify who owns and approves a cross-domain edge when one domain references an entity or identifier owned by another domain, including change notification and deprecation rules.

* **Per-domain isolation & trade-offs:** Explain how a multi-domain query resolves entitlements **per domain and product** so access in one Sub-LoB or Domain never implies access in another, and how failure or staleness in one domain remains isolated. Analyze key trade-offs (deeply nested hierarchy names vs. concise consumer APIs; domain autonomy vs. cross-domain standardization; unified schema vs. domain-segmented schemas/federation).

### Customer identity and product contracts

* Identify which customer master or identity service issues the enterprise party ID. Model the mapping from that ID to source-specific customer and account keys. Cover effective dates, merged and split IDs, unresolved matches, and identity-data freshness.

* Build a source and ownership matrix for profile, cards, mortgages, deposits, investments, and transactions across their respective `LoB -> Sub-LoB -> Domain` paths. Include canonical fields, entity grain, authoritative interface, join keys, freshness, classification, entitlements, failure behavior, and domain owner. Mark unknown sources as placeholders.

* Distinguish a person or organization, an account or contract, a card instrument, a holding or position, and a transaction or ledger event. Model account relationships and roles such as owner, joint holder, authorized user, borrower, and beneficiary. Explain how relationship roles and caller permissions interact.

* Specify date and timezone semantics, posted versus pending activity, stable transaction IDs, deduplication, and amounts with currency. Address joint accounts, duplicate events across domains, and investment positions with their own valuation timestamp. Treat the stitched view as sections with per-source timestamps unless the source contracts support a shared snapshot.

### Semantic standard: Apache Ossie

Use [Apache Ossie](https://github.com/apache/ossie) (incubating; formerly Open Semantic Interchange, OSI) as the interchange format for semantic models, ontologies, and the mappings between them. Pin the Ossie spec version (the repository currently declares `0.3.0.dev0`) and the validator and Python SDK versions in the repository. Treat Ossie as a dependency the firm must track: it is incubating, its query-interface layers 2 and 3 are drafts, and its ontology spec notes that parser and converter support for standalone mapping documents is not yet available. Mark each of these for validation against the pinned release before committing to production use.

| Ossie document | What it carries | Platform use |
| ----- | ----- | ----- |
| Semantic model (`core-spec`) | Datasets with primary and unique keys, fields, relationships (`from`/`to` columns), metrics, `ai_context` (instructions, synonyms, examples) | The logical datasets of one data product: entity grain, keys, approved cross-domain edges, reusable metrics, and the synonyms and examples that feed OpenSearch |
| Ontology (`ontology/ontology.json`) | Concepts (`EntityType`, `ValueType`), `extends`, `identify_by`, relationships with multiplicities, `requires` constraints, `iri`, `prefixes` | Enterprise shared concepts (such as `Party` and `Money`) and domain concepts. Compile to RDF/OWL classes and SHACL shapes for Neptune |
| Mapping (`ontology/mapping.json`) | `ontology_ref`, `semantic_model_ref`, `concept_mappings` with object and link mappings over model fields | The binding from logical fields to concepts. Compile to Neptune binding edges and the typed query registry |

Rules for the design:

* **One document per purpose.** Write one semantic model document per data product logical model, one enterprise ontology for shared concepts, domain ontologies that extend it, and exactly one mapping document per ontology and semantic model pair, as the Ossie spec requires.
* **Stable identity.** Derive Ossie `name` values, concept names, and `iri` values from stable IDs rather than from the `LoB / Sub-LoB / Domain / Data Product` path. Keep the DataHub URN to Ossie `name` crosswalk in the platform overlay so organizational renames never change a public reference.
* **Platform overlay for what Ossie does not carry.** Ossie does not model ownership, access policy, GraphQL naming, freshness, engine bindings, or timeouts. Keep these in a platform overlay contract that references Ossie documents by `name` and version. Use `nonportable_extensions` only for a vendor token registered in the Ossie extensions registry, and never as the source of truth for policy.
* **Portable expressions.** Keep field and metric SQL within the Ossie portable expression subset (`expression_language.md`). Review Snowflake and Athena bindings separately in the overlay.
* **Ontology to RDF.** Ossie ontologies are not RDF. The platform owns the Ossie to OWL/RDF and SHACL compiler, and it maps `requires` constraints to SHACL where they are expressible. Before building it, evaluate `apache/ossie-converters` and the community proof of concept [`simardeep1792/ossie-owl-bridge`](https://github.com/simardeep1792/ossie-owl-bridge), and treat both as unverified until tested against the firm's ontologies.
* **Contribute gaps upstream.** Raise missing capabilities with the Ossie working groups rather than forking the spec.

### DataHub onboarding and semantic generation


Design this as a repeatable pipeline with sample repository paths, supported SDK or CLI calls, execution identities, CI checks, and retry behavior. Confirm the firm’s DataHub version and edition before selecting native features or event hooks. Provide scheduled reconciliation as a baseline, with event-driven updates as an option.

1. **Discover and register physical assets.** Run DataHub ingestion for Snowflake and the lake’s relevant catalog and table formats such as Glue and Iceberg. Reuse the ingested dataset URNs, platform instances, environments, schemas, and available lineage. Reconcile duplicate representations of the same serving object. Create actual tables or views in the product deployment pipeline. Catalog ingestion registers their metadata.

2. **Create domains and data products as code.** Map `Bank -> LoB -> Sub-LoB -> Domain -> Data Product` onto DataHub Domains, sub-domains, and Data Products with stable IDs, owners, glossary terms, asset membership, and approved output-port dataset URNs. Show a DataHub-compatible product YAML and deployment command for the installed version. Keep it distinct from the firm's semantic contract. Define ownership of each metadata field so connector ingestion and product onboarding do not overwrite each other's changes.

3. **Link logical datasets to physical outputs.** Express each data product's logical model as an Apache Ossie semantic model document, and register its approved version in DataHub. Use native DataHub Logical Models if supported. Otherwise keep the Ossie documents and crosswalks in Git, referenced from DataHub through supported metadata. Include logical entity grain, stable field IDs, physical field bindings, types, units, keys, freshness, labels, and approved cross-domain relationships. Flag missing bindings and schema drift for review. Require owner approval for business definitions and joins.

4. **Map catalog domains to public GraphQL names.** Define an explicit mapping from stable `LoB / Sub-LoB / Domain / Data Product` IDs to root fields, prefixed GraphQL type names, and Strawberry modules. GraphQL has no native namespaces within a schema. Show how customer360 composes profile, cards, mortgages, deposits, investments, and paginated transactions. Separate catalog identity, GraphQL naming, RDF IRI namespaces, and authorization scope. Prevent collisions and keep catalog renames from silently changing public fields. Explain when independent schemas or federation would be justified.

5. **Generate reviewable serving artifacts.** Pin the DataHub metadata snapshot, the Ossie documents, and the platform overlay contract. Validate every Ossie document before compilation. Compile GraphQL SDL, Strawberry types or module bindings, resolver-to-operation mappings, RDF/OWL classes and relationships from the Ossie ontology, SHACL shapes, OpenSearch documents from `ai_context`, and a typed query registry. Generate safe structural constraints such as types and cardinality where contracts specify them. Require curated rules for joins, business definitions, exposed fields, access, and executable templates. Diff the GraphQL schema, validate SHACL and bindings, and exercise the generated resolvers before promotion.

6. **Stage and activate a versioned release.** Stage compatible versions in Neptune and OpenSearch. Deploy or preload compatible GraphQL schema and resolver code before activating the manifest. Handle old and new pods during rollout. Make sync idempotent, detect additions, drift and deletions, and require approval before change reaches the public API. Show who owns the catalog write, compilation, publication, activation, and rollback steps.

Provide a worked trace for one transaction field from DataHub output-port URN (`Bank -> LoB -> Sub-LoB -> Domain -> Data Product`) to logical field, public GraphQL field, RDF predicate, SHACL shape, OpenSearch document, approved operation, and Snowflake or Athena binding. Use synthetic values and include one physical-to-logical mapping and one generated artifact excerpt per format.

### Control plane

* Specify the versioned registries for data product contracts, ontology and shapes, physical mappings, cross-domain relationship edges, approved operations and query templates, policy configuration, evaluation fixtures, and ownership metadata. Show illustrative YAML for one data product and one operation. Include owners, hierarchy path, typed inputs, supported fields, mandatory scope, source references, and timeout or row limits.

* Describe a Git and CI/CD workflow with Apache Ossie validation gates, owner approvals (including cross-domain edge approvals where applicable), SHACL and mapping validation, compatibility checks, policy regression tests, and promotion through dev, test, and production. Have an EKS publishing worker stage matching Neptune and OpenSearch versions before activating a single manifest. Include a sample manifest naming the exact graph and index, bundle versions, the DataHub snapshot digest, the Ossie spec and validator versions, SDL and resolver build compatibility, approved bindings, and checksums.

* **Ossie validation gates.** Run these gates on every pull request, in order, and block the merge when any gate fails. Archive each report with the release.

  | Gate | Check | Example command or tool |
  | ----- | ----- | ----- |
  | 1. Schema and semantic validation | Validate every semantic model, ontology, and mapping document against its Ossie schema | `uv run validation/validate.py models/*.yaml`<br/>`uv run validation/validate.py ontologies/*.yaml --schema ontology/ontology.json`<br/>`uv run validation/validate.py mappings/*.yaml --schema ontology/mapping.json` |
  | 2. SDK round trip | Load each document with `OssieSemanticModel.from_ossie_yaml` or `OssieOntologyModel.from_ossie_yaml`. These reject duplicate keys. Re-serialize and compare | Ossie Python SDK |
  | 3. Portability report | Produce the portability report and require approval for any `nonportable_extensions` entry | `validate.py <model> --report` |
  | 4. Compliance fixtures | Run the Ossie expression and, if adopted, query compliance cases against the platform's execution path | `compliance/` suite |
  | 5. Cross-document checks | Mapping `ontology_ref` and `semantic_model_ref` names resolve, one mapping exists per pair, IRIs and prefixes do not collide between enterprise and domain ontologies, and every public field has a stable ID | Platform CI |
  | 6. Compile and verify | Generate OWL/RDF and SHACL, validate synthetic data against the shapes, and generate SDL | Platform compiler |
  | 7. Platform gates | Referenced DataHub URNs exist in the pinned snapshot, ownership and classification are present, bindings resolve, policy regression tests pass, and the GraphQL schema diff has no unapproved breaking change | Platform CI |
  | 8. Approvals | Domain owner approval, enterprise ontology steward approval for shared concepts, and security approval for policy changes | Control-plane API |

  Verify the exact commands, flags, and exit codes against the pinned Ossie release. Fail closed if the validator or SDK version in CI differs from the pinned version.

* Explain single-writer or compare-and-set activation, idempotent retries, failed staging, request-level version pinning, rollback compatibility, and retention of prior releases. Distinguish a release-pinned policy configuration from current caller entitlements and emergency revocation, which must be enforced even for stale or cached plans.

* Define which service owns and writes each artifact. Show publisher and reader IAM boundaries. Show how security and operations can identify the release, policy decision, and source executions that produced a response.

### API surface

Specify and return two API families. They run as separate deployments with separate identities. The control plane writes. The query API only reads the active release.

**Control-plane API** (internal; REST with an OpenAPI contract is recommended because these are state transitions and commands. Justify GraphQL mutations if the firm prefers them). Callers are CI/CD, domain owners, approvers, and operators. Every write is idempotent by an `Idempotency-Key` or a content digest, and every response carries a trace ID. The following endpoints are the starting point; propose additions.

| Capability | Endpoint | Purpose | Caller |
| ----- | ----- | ----- | ----- |
| Validate | `POST /control/v1/validations` | Dry-run the Ossie gates and platform gates for a Git SHA or inline documents. Return a per-gate report. | CI/CD |
| Registry | `PUT /control/v1/{kind}/{name}/versions/{version}`<br/>`GET /control/v1/{kind}/{name}[/versions/{version}]` | Register and read immutable, digest-addressed versions. `kind` is `semantic-models`, `ontologies`, `mappings`, `overlays`, `operations`, or `policy-configs`. | CI/CD, owners |
| DataHub snapshot | `POST /control/v1/datahub/reconciliations`<br/>`GET /control/v1/datahub/snapshots/{digest}` | Reconcile DataHub, pin a snapshot digest, and write registered artifact versions back to DataHub. | CI/CD, scheduler |
| Change and approval | `POST /control/v1/changes`<br/>`POST /control/v1/changes/{id}/approvals`<br/>`GET /control/v1/changes/{id}` | Track a change set and record owner, steward, and security approvals. | Owners, approvers |
| Release | `POST /control/v1/releases`<br/>`GET /control/v1/releases/{id}`<br/>`GET /control/v1/releases?env=` | Create a candidate from a snapshot digest and artifact versions. List releases per environment. | CI/CD |
| Release lifecycle | `POST /control/v1/releases/{id}:stage`<br/>`:verify`<br/>`:activate`<br/>`:rollback` | Stage Neptune and OpenSearch versions, verify compatibility, activate with compare-and-set (`expectedActiveReleaseId`), and roll back to a retained release. | Publisher worker, operators |
| Active manifest | `GET /control/v1/manifest/active?env=` | Read the single active manifest pointer, with checksums. | Query API, operators |
| Evaluation | `POST /control/v1/evaluations`<br/>`GET /control/v1/evaluations/{id}` | Run policy-regression and golden-query fixtures against a candidate release. | CI/CD |
| Audit | `GET /control/v1/audit/traces/{traceId}` | Resolve the release, policy decision, and source executions behind a response. | Security, operations |
| Health | `GET /healthz`, `GET /readyz` | Liveness and readiness. | Platform |

**Data-plane APIs** (served by the query API from the active release):

| Interface | Endpoint | Purpose |
| ----- | ----- | ----- |
| Typed GraphQL | `POST /graphql` | Deterministic reads and release-scoped catalog discovery. Introspection and schema exposure are filtered by caller scope. |
| Natural language | `POST /nl/v1/query` | Accept a request, resolve it to an approved operation and typed arguments, and return a result. `planOnly=true` returns the typed plan and required scopes without reading data. |
| Release info | `GET /v1/release` | Report the active release ID and schema version for the caller's environment. |

GraphQL starting point. Discovery fields read the release and never touch source systems. Domain roots such as `customer360` are generated from the approved mapping of stable `LoB / Sub-LoB / Domain / Data Product` IDs to public names. Other domains add their own roots in the same way. Propose the final names. Return a section only when the caller is entitled to it, so absence does not disclose a restricted product.

```graphql
type Query {
  # Discovery from the active release; no source reads
  release: ReleaseInfo!
  domains(parent: ID): [DomainNode!]!
  dataProducts(domain: ID!, first: Int = 25, after: String): DataProductConnection!
  concepts(search: String, domain: ID, first: Int = 25, after: String): ConceptConnection!
  operations(domain: ID, first: Int = 25, after: String): OperationConnection!
  explain(operationId: ID!, args: JSON): PlanExplanation!   # plan and required scopes, no source reads

  # Use case 1: Customer 360 (domain roots are generated per approved mapping)
  customer360(customerId: ID!, sections: [C360Section!], window: DateRange): Customer360

  # Later phase: Ossie wide-table query, restricted to approved metrics and dimensions
  semanticQuery(model: ID!, dimensions: [String!], metrics: [String!], filter: String, first: Int = 100, after: String): SemanticResult!
}

type Customer360 {
  customerId: ID!
  traceId: ID!
  profile: ProfileSection
  creditCards: CardsSection
  mortgages: MortgagesSection
  deposits: DepositsSection
  investments: InvestmentsSection
  transactions(first: Int = 50, after: String, window: DateRange): TransactionConnection
}

type SectionMeta { state: SectionState!, asOf: DateTime, releaseId: ID! }
enum SectionState { AVAILABLE STALE UNAVAILABLE }
enum C360Section { PROFILE CARDS MORTGAGES DEPOSITS INVESTMENTS TRANSACTIONS }
```

Specify the section types, pagination, error model, query depth and cost limits, persisted-operation policy, and which fields are eligible for the aggregate cache. Do not add mutations or subscriptions: the platform is read-only.

### Data plane and query execution

* Provide a sample GraphQL query and response for a Customer 360 request, with cursor pagination for transactions and explicit section freshness and availability. Show which selections trigger backend reads. Provide a corresponding natural-language request and typed plan JSON, including the resolved operation, authorized product sections, normalized date range, and limits. Clearly distinguish caller-provided values from server-derived access context.

* Use approved operation IDs and parameterized SQL or fixed, explicitly scoped SPARQL templates with safely bound or encoded values. Have the model propose an intent and arguments. Require deterministic validation and authorization before execution. Define the behavior for ambiguous intent or identity, unsupported requests, GraphQL aliases or oversized selections, missing permissions, and cross-domain reads.

* Show how authorized customer and account scope reaches each physical source across domains. Derive access from authenticated caller identity and authorized purpose, business unit/LoB, or tenant as applicable. Apply mandatory row and field restrictions at the strongest supported source boundary. If using Neptune named graphs, explain how the executor enforces graph scope and what isolation requires separate resources. If using Athena, explain whose identity Lake Formation evaluates and how a shared execution role preserves the caller's restrictions.

* Define bounded parallel reads, batching, per-source deadlines, cancellation, downstream concurrency limits, and circuit breaking. Use paginated reads and stable ordering for high-volume activity. Treat authorization and required identity failures as fail-closed. Define how optional source failures, absent data, and stale data appear without disclosing restricted products.

* Compare live fan-out, a governed materialized Customer 360 read model, and a hybrid. Recommend one for the pilot and state what measured latency, load, freshness, or reliability would justify a change. Include a capacity model using request rate, cache hit rate where applicable, calls per source, and concurrency. Label example targets as proposed.

### Metadata projections and cached business data

Include an ownership and storage matrix for DataHub, Git/S3, Neptune, OpenSearch, ElastiCache, the AWS data lake, and Snowflake. For each, identify authoritative or derived content, writer, readers, release or watermark, freshness, rebuild, and access control.

* **DataHub and Git/S3.** DataHub is the single source of truth for metadata: catalog facts, hierarchical domain/product membership, ownership, glossary, available lineage, and the registered versions of each Ossie document and overlay contract. Git holds the authoring workspace and review history. S3 holds immutable release bundles. The request path consumes a deployed release. It can serve typed requests without contacting DataHub per request. Every derived store can be rebuilt from a pinned DataHub snapshot and the approved artifacts.

* **Neptune and OpenSearch.** Find candidate glossary terms, synonyms, product and field descriptions in OpenSearch, filtered by release and permitted domain scopes. Traverse the approved RDF relationships in Neptune from business term to logical entity, approved cross-domain join or operation, and physical binding. Show a small scoped SPARQL metadata lookup and the typed plan it supports. Compile that plan to a vetted, parameterized SQL template. Keep metadata traversal separate from running SQL on business data and from any independently governed customer relationship projection.

* **ElastiCache metadata and plans.** Cache canonical terms and reusable plans by release and applicable scope. Re-authorize every request before data access, including requests using a cached plan.

* **ElastiCache aggregates.** Show a separate writer path from durable aggregates in the lake or Snowflake through a batch or incremental publication job. Use posted 30-day transaction totals by permitted account and currency as the example. Define grain, watermark, as-of timestamp, version, TTL, stale limits, out-of-order protection, and reconciliation. Authorize before lookup or fallback, protect identifiers in keys, and handle revocation and deletion. A customer-wide total covering restricted accounts cannot serve a caller authorized for only a subset. Prefer account-grain aggregates or a separately authorized product-level total. Show eligible GraphQL fields and the behavior for a fresh hit, stale hit, miss, and failed refresh. Keep detailed activity paginated at the governed source.

* **AWS data lake and Snowflake.** Compare source-local SQL, bounded fan-out, and materialization for cross-source reads. Identify the execution identity seen by Lake Formation and Snowflake and how customer scope survives a shared service role. Describe governed views, source-side access or masking where supported, per-engine limits, and matching semantics for any fallback. Keep Snowflake and Athena bindings separately reviewed.

### Security, operations, and delivery

* Draw private network and workload identity boundaries. Cover secrets, encryption, masking, and PII handling in LLM calls, indexes, caches, traces, and audit records. Separate consumer, source publisher, release approver, and runtime roles. Explain how query results, errors, and logs avoid revealing inaccessible products or records.

* Define measures for correct operation and filter selection, data reconciliation, policy enforcement, p95 latency, source availability, freshness, and cost per request. Include test cases for joint ownership, account relationship changes, cross-domain permission boundaries, revocation, source timeouts, mismatched publication versions, and cache isolation.

* Deliver a phased backlog with ownership, dependencies, acceptance criteria, and decision records. Start with one DataHub-registered transaction product, one approved read and one serving engine. Add profile and deposits/cards, natural-language planning, one measured aggregate-serving use case, then mortgages and investments. Show how the target architecture supports all domains and LoB/Sub-LoB hierarchies from the start while keeping pilot dependencies small. Identify decisions the firm must make before committing to the production design.

## Required diagrams

Return C4 **L1 System Context**, **L2 Containers**, and **L3 Components** for the query service. Include a separate **deployment view** for EKS, network, and managed-service boundaries, and a **CI/CD view of the Apache Ossie validation gates**. Add sequence diagrams for a Customer 360 read and a control-plane release. Style all block diagrams with a free-form layout rather than forced tiers, pastel semantic coloring, two-line descriptive cards, and orthogonal connectors with rounded corners, short verb labels, and minimal crossings. Author block diagrams as SVG files under `diagrams/archive/v6/`, because Mermaid cannot route this connector style. Keep sequence diagrams in Mermaid. Put essential detail below each diagram. The following views are the starting point.

### C4 L1 · System context

![C4 L1 system context](../diagrams/archive/v6/c4_l1_system_context.svg)

Consumers (Digital channels and internal teams) reach the platform through typed GraphQL or natural-language requests. Product owners change the platform only through CI/CD and the control-plane API. DataHub is the single source of truth for metadata. Customer 360 is use case 1 on a domain-agnostic platform.

### C4 L2 · Containers and stores

![C4 L2 containers and stores](../diagrams/archive/v6/c4_l2_containers.svg)

### C4 L3 · Query service components

![C4 L3 query service components](../diagrams/archive/v6/c4_l3_query_service_components.svg)

### Deployment · EKS and managed-service boundaries

![Deployment view](../diagrams/archive/v6/deployment_eks_boundaries.svg)

Treat the placement and endpoint connectivity as a proposed topology. Specify the final VPC routing, workload identities, and allowed egress in the design.

### CI/CD · Apache Ossie validation gates

![CI/CD Ossie validation gates](../diagrams/archive/v6/ci_cd_ossie_validation_gates.svg)

Every Ossie semantic model, ontology, and mapping passes schema validation, SDK round trip, portability reporting, cross-document checks, compilation, and platform gates before approval. A failure at the first two gates blocks the change with the validator report on the pull request.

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
    participant C as CI/CD
    participant P as Publishing Worker
    participant S as Catalog & Stores
    participant M as Active Manifest

    O->>C: Submit approved Ossie models, ontology & mappings
    C->>S: Reconcile DataHub & pin snapshot
    C->>C: Validate Ossie documents (schema, SDK, portability)
    alt Ossie validation fails
        C-->>O: Block change with validator report
    else Valid
        C->>C: Compile OWL/RDF, SHACL, SDL & bindings
        C->>P: Package immutable release bundle
        P->>S: Stage graph & index versions
        P->>S: Verify staged versions
        P->>P: Verify resolver/schema compatibility
        alt Ready
            P->>M: CAS activate release
        else Verification failed
            P-->>C: Abort & report failure
        end
    end

```

## Official references to check against the firm deployment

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

## Expected response structure

1. Executive recommendation and the decisions that need firm input.

2. Assumptions, hierarchical namespacing (`Bank -> LoB -> Sub-LoB -> Domain -> Data Product -> Logical -> Physical`), cross-domain governance, domain model, and product ownership matrix.

3. C4 views, deployment view, and sequences.

4. DataHub onboarding automation, Apache Ossie authoring and validation gates, control-plane responsibilities, artifact examples, and release lifecycle.

5. Control-plane and data-plane API contracts, data-plane walkthrough, namespace mapping, sample GraphQL, typed plan, source routing, and payload.

6. Storage matrix, aggregate publication, authorization, resilience, sizing, and acceptance criteria.

7. Pilot milestones, ownership, and decision records.

End with the first engineering deliverable. Onboard one synthetic transaction product in DataHub, author its Apache Ossie semantic model and mapping, pass the Ossie validation gates in CI/CD, compile and publish its semantic metadata, and verify an authorized GraphQL read against one real serving engine in a test environment. Add natural-language and cached aggregate serving after the reference result and catalog-to-schema automation pass.