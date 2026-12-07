# Semantic Services tutorials

Design material for a read-only **Semantic Services platform** on AWS for a financial firm. The platform serves governed semantic reads across LoBs and domains through typed GraphQL and natural-language APIs. Customer 360 is use case 1, not the scope.

Key design choices:

* **DataHub** is the single source of truth for metadata.
* **[Apache Ossie](https://github.com/apache/ossie)** (formerly Open Semantic Interchange) is the interchange format for semantic models, ontologies, and mappings, validated by the control plane's validation gates.
* **Neptune, OpenSearch, ElastiCache, and S3 bundles** are derived, rebuildable projections of a pinned DataHub snapshot plus approved artifacts.
* A **control-plane API** publishes versioned releases. The **query API** serves only the active release and enforces live entitlements.

All data and names are synthetic.

## Start here

| File | Purpose |
| ----- | ----- |
| [ARCHITECTURE.md](ARCHITECTURE.md) | **Platform architecture.** Building blocks, C4 and deployment diagrams, hierarchical namespacing, Apache Ossie rules, DataHub onboarding, control-plane validation gates, API surface, storage matrix, and workload identities. |
| [SEMANTIC_SERVICES_TUTORIALS.md](SEMANTIC_SERVICES_TUTORIALS.md) | AI-assistant prompt instructions. Attach it alongside [ARCHITECTURE.md](ARCHITECTURE.md) to generate a firm-specific architecture proposal. |
| [reference_sample/](reference_sample/README.md) | Validated reference sample (a fictional bank): hierarchy, catalog, Ossie documents, platform overlay, GraphQL modules, RDF and SHACL, sample data, and checks. |
| [IMPLEMENTATION.md](IMPLEMENTATION.md) | Phased implementation plan, scale assumptions, decisions needed, risks, and staffing. |
| [REPO_STRUCTURE.md](REPO_STRUCTURE.md) | Recommended multi-repo layout separating `semantic-control-plane`, `semantic-query-service`, `semantic-contracts`, `semantic-aggregate-refresh`, `semantic-authoring-ui`, and `semantic-platform-infra`. |
| [END_TO_END_FLOW.md](END_TO_END_FLOW.md) | Sunny-day flow from product registration through approval, release, and a customer query. |
| [registry/](registry/README.md) | Postgres registry design: data model, change lifecycle (`DRAFT` to `PUBLISHED`), approval rules, and a schema tested on a real PostgreSQL. |
| [NAMING_STANDARDS.md](NAMING_STANDARDS.md) | Naming conventions for files, identifiers, GraphQL, and operations. |

## Contents

```
semantic-services/
├── ARCHITECTURE.md                     Platform architecture, diagrams, APIs, and governance
├── SEMANTIC_SERVICES_TUTORIALS.md      AI-assistant prompt wrapper referencing ARCHITECTURE.md
├── IMPLEMENTATION.md                   Phased implementation plan
├── REPO_STRUCTURE.md                   Recommended multi-repo topology and boundaries
├── END_TO_END_FLOW.md                  Sunny-day flow, registration to query
├── NAMING_STANDARDS.md                 Naming conventions
├── README.md
├── reference_sample/                   Reference sample (own README)
├── registry/                           Postgres registry: schema, workflow design, tests
├── diagrams/                           SVG diagrams used by the current instructions
│   └── archive/v6/                     SVG diagrams used by the archived v6
└── archive/                            Superseded versions kept for reference
    └── SEMANTIC_SERVICES_TUTORIALS_V6.md
```

## Version history

| Version | Change |
| ----- | ----- |
| v6 | Reframed as a domain-agnostic Semantic Services platform. Added Apache Ossie, DataHub as metadata source of truth, a merged consumer class, control-plane and GraphQL API surface, Ossie CI/CD gates, and SVG block diagrams with rounded orthogonal connectors. Archived in [archive/](archive). |
| v7 (current) | Integrated the reference sample and corrected the design where it disagreed: cross-domain links are overlay edges, one ontology with IRIs prefixed per domain, reified n-ary relationships, and SHACL-SPARQL for cross-entity rules. Replaced the Git and CI/CD authoring flow with a Postgres registry and a control-plane change workflow: Ossie gates now run in the control plane on submit, and the API, diagrams, and sequence diagram follow. Split all platform architecture content into [ARCHITECTURE.md](ARCHITECTURE.md) and kept [SEMANTIC_SERVICES_TUTORIALS.md](SEMANTIC_SERVICES_TUTORIALS.md) as the AI-assistant prompt wrapper. Files are now unversioned, and older versions live in `archive/`. |

Earlier versions (v3 to v5, the original Customer 360 instructions and their diagram revisions) were removed.

## Diagrams

* Block diagrams (C4 L1 to L3, deployment, control-plane Ossie validation gates, worker pools and fan-out) are hand-built SVGs in [diagrams/](diagrams). Edit the SVG directly. [ARCHITECTURE.md](ARCHITECTURE.md) references the current files. The archived v6 uses its own copies in [diagrams/archive/v6/](diagrams/archive/v6).
* Sequence diagrams are Mermaid blocks inside [ARCHITECTURE.md](ARCHITECTURE.md) and [END_TO_END_FLOW.md](END_TO_END_FLOW.md). VS Code's built-in Markdown preview renders Mermaid in recent versions. Older versions need a Mermaid preview extension.
* Mermaid cannot draw rounded orthogonal connectors, which is why the block diagrams are SVG.

## Validate the sample

The Ossie documents are checked with the Apache Ossie validator, and everything else with the sample's script. See [reference_sample/README.md](reference_sample/README.md#run-the-checks) for the commands. Run the script below from this folder.

```sh
pip install pyyaml graphql-core rdflib pyshacl
python reference_sample/tools/validate_sample.py
```

## Caveats

* Apache Ossie is incubating, and the spec version used here is `0.3.0.dev0`. Pin and re-verify against the release the firm adopts.
* The GraphQL, RDF, and SHACL files in the sample are hand-written stand-ins for what the platform compiler would generate.
* Nothing here is validated against a real DataHub, AWS, or Snowflake deployment.
