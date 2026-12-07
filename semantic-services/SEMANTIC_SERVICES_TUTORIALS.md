# AI assistant prompt: Semantic Services platform architecture proposal

Attach this file together with [ARCHITECTURE.md](ARCHITECTURE.md) to an AI assistant (such as Claude) to produce a firm-specific architecture proposal. If you have approved enterprise standards, product contracts, an identity model, or source inventories, attach those as additional inputs. Use synthetic customer examples throughout.

## Inputs to attach

* [ARCHITECTURE.md](ARCHITECTURE.md) — Target architecture, building blocks, C4 and deployment views, Apache Ossie rules, DataHub onboarding pipeline, control-plane validation gates, API surface, storage matrix, and workload identities.
* [registry/README.md](registry/README.md) — PostgreSQL registry data model, change workflow, and approval rules.
* [reference_sample/README.md](reference_sample/README.md) — Validated synthetic bank sample (`Dummy Bank`) showing the required shape and style of every artifact. Replace its values with the real design; do not copy them as firm decisions.
* [NAMING_STANDARDS.md](NAMING_STANDARDS.md) — Naming and stable-ID conventions.
* [IMPLEMENTATION.md](IMPLEMENTATION.md) — Phased implementation plan and open decisions.

## Role and objective

Act as a principal data platform architect for a financial firm. Using [ARCHITECTURE.md](ARCHITECTURE.md) as the baseline, write a buildable architecture proposal for a read-only **Semantic Services platform** on AWS suitable for design review by data product owners, enterprise architecture, security, and the engineering team that will build and operate it.

Keep platform components, naming, and APIs domain-agnostic (**Customer 360 is use case 1**, not the scope), and demonstrate how a second, non-customer domain onboards without platform code changes.

## First use case scenarios to demonstrate

Design for and walk through:

1. **Full Customer 360 request:**
   > For customer C100, show the permitted profile, credit cards, home mortgages, savings and deposits, investment accounts, and the latest posted transactions for the last 30 days.
2. **Typed GraphQL operation** for the same request, with cursor pagination, per-section freshness, and availability status (extending [customer360.graphql](reference_sample/graphql/examples/customer360.graphql) and [customer360.response.json](reference_sample/graphql/examples/customer360.response.json)).
3. **Narrower natural-language request** with its resolved typed plan JSON, normalized date range, server-derived scope, and limits.
4. **Partial-entitlement consumer** who is entitled to deposit accounts but has no investment access (showing non-disclosure of restricted products).
5. **Worked field trace** for one transaction field from DataHub output-port URN through logical field, GraphQL field, RDF predicate, SHACL shape, OpenSearch document, approved operation, and Snowflake/Athena binding (modeled on [TRACE_POSTED_TRANSACTION_AMOUNT.md](reference_sample/docs/TRACE_POSTED_TRANSACTION_AMOUNT.md)).

## Authoring rules for the proposal

* Separate **pilot scope**, **target architecture**, and **open decisions**.
* Label all assumptions about source systems, data ownership, identity, scale, freshness, and policy. Mark unknown sources as placeholders.
* Revise the reference diagrams in [ARCHITECTURE.md](ARCHITECTURE.md#architecture-views-and-diagrams) whenever your design decisions change the flows. Keep block diagrams as SVG (free-form layout, pastel semantic coloring, two-line cards, orthogonal rounded connectors) and sequence diagrams in Mermaid.
* Verify specific AWS, DataHub, and Apache Ossie capabilities against the official references in [ARCHITECTURE.md](ARCHITECTURE.md#official-references) and mark features that depend on the firm's deployment or edition for validation.
* Extend the three-domain sample (`Party`, `Deposits`, `Transactions`) to cover cards, mortgages, investments, revocation, and cache isolation.

## Expected response structure

1. Executive recommendation and the decisions that need firm input.
2. Assumptions, hierarchical namespacing (`Bank -> LoB -> Sub-LoB -> Domain -> Data Product -> Logical -> Physical`), cross-domain governance, domain model, and product ownership matrix.
3. C4 views (L1–L3), deployment view, control-plane Ossie validation gates view, and sequence diagrams (Customer 360 read and control-plane release).
4. DataHub onboarding automation, Apache Ossie authoring and validation gates, control-plane responsibilities, artifact examples, and release lifecycle.
5. Control-plane and data-plane API contracts, data-plane walkthrough, namespace mapping, sample GraphQL, typed plan, source routing, and response payload.
6. Storage ownership matrix, aggregate publication, authorization, resilience, sizing/capacity model, and acceptance criteria.
7. Pilot milestones, ownership, testing strategy, and decision records.

End with the **first engineering deliverable**: onboard one synthetic transaction product in DataHub, author its Apache Ossie semantic model and mapping through the control-plane API, pass the Ossie validation gates and approvals, compile and publish its semantic metadata, and verify an authorized GraphQL read against one real serving engine in a test environment. Add natural-language and cached aggregate serving after the reference result and catalog-to-schema automation pass.
