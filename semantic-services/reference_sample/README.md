# Reference sample

A small, synthetic bank (the fictional "Dummy Bank") that exercises every layer of the Semantic Services design for customers, deposit accounts, and posted transactions. It is the reference for the shape of the artifacts in [ARCHITECTURE.md](../ARCHITECTURE.md).

All data is made up. Nothing here connects to a real system.

## Hierarchy

`Bank -> LoB -> Sub-LoB -> Domain -> Data Product -> Logical Dataset -> Physical Dataset`

| Domain (stable ID) | Path | Data product | Logical datasets | Physical datasets (primary) |
| ----- | ----- | ----- | ----- | ----- |
| Party (`dom_party`) | `dbk.ent.shared.party` | `dp_customer_master` | `customer`, `customer_identity` | Snowflake views `dbk_party.core.customer_v`, `customer_identity_v` |
| Deposits (`dom_deposits`) | `dbk.cb.retail.deposits` | `dp_deposit_accounts` | `account`, `account_holder` | Snowflake views `dbk_deposits.core.account_v`, `account_holder_v` |
| Transactions (`dom_transactions`) | `dbk.cb.retail.transactions` | `dp_posted_transactions` | `posted_transaction` | Glue/Iceberg `dbk_transactions.posted_transaction`, with Snowflake view `dbk_txn.core.posted_transaction_v` as the approved fallback |

Party sits in an enterprise LoB and is shared. Deposits and Transactions sit in Consumer Banking and reference Party through contract-governed edges.

## Relations

```mermaid
erDiagram
    CUSTOMER ||--o{ ACCOUNT_HOLDER : "holds through"
    ACCOUNT ||--o{ ACCOUNT_HOLDER : "is held by"
    ACCOUNT ||--o{ TRANSACTION : "receives"
    CUSTOMER ||--o{ CUSTOMER_IDENTITY : "has source keys"
    CUSTOMER {
        string customer_id PK
        string party_type
        string status
    }
    CUSTOMER_IDENTITY {
        string customer_id FK
        string source_system
        date valid_from
    }
    ACCOUNT {
        string account_id PK
        string account_type
        string status
        string currency
    }
    ACCOUNT_HOLDER {
        string account_id FK
        string customer_id FK
        string holder_role
        date effective_from
    }
    TRANSACTION {
        string transaction_id PK
        string account_id FK
        decimal amount
        string direction
    }
```

| Edge | Crosses domains | Declared in |
| ----- | ----- | ----- |
| `customer_identity` to `customer` | No (Party) | Ossie relationship in `customer_master` |
| `account_holder` to `account` | No (Deposits) | Ossie relationship in `deposit_accounts` |
| `account_holder.customer_id` to `customer.customer_id` | Yes | `edge_holder_to_customer` in the overlay |
| `posted_transaction.account_id` to `account.account_id` | Yes | `edge_transaction_to_account` in the overlay |

## Layout

```
reference_sample/
├── catalog/                       DataHub-side facts
│   ├── hierarchy.yaml             Bank > LoB > Sub-LoB > Domain > Data Product, stable IDs
│   ├── data_products/             DataHub data product definitions (DataHub fields only)
│   ├── logical_datasets.yaml      Logical datasets, keys, and primary/fallback bindings
│   └── physical_datasets.yaml     Physical datasets, columns, and classifications
├── semantic/
│   ├── ossie/                     Apache Ossie documents (validated with the Ossie validator)
│   │   ├── models/                Semantic models, one per data product
│   │   ├── ontology/              One ontology: Customer, Account, Transaction
│   │   └── mappings/              One mapping per (ontology, model) pair
│   └── overlay/                   Platform contract: what Ossie does not carry
│       ├── *.overlay.yaml         Ownership, GraphQL names, exposure, policy, freshness, limits
│       ├── cross_domain_edges.yaml  Approved cross-domain relationships
│       └── operations.yaml        Approved operations and parameterized templates
├── graphql/
│   ├── modules/                   SDL per domain, plus platform, edges, and Customer 360 composition
│   └── examples/                  Queries and one response consistent with the sample data
├── rdf/
│   ├── dummy_bank.ttl             RDF/OWL vocabulary projected from the Ossie ontology
│   └── shapes/                    SHACL shapes per domain
├── sample_data/                   Synthetic CSVs: customers, accounts, holders, transactions
├── docs/TRACE_POSTED_TRANSACTION_AMOUNT.md   One field traced through every layer
├── tools/validate_sample.py       GraphQL, SHACL, and cross-file consistency checks
└── build/                         Created by validate_sample.py: composed schema and sample data as RDF. Not committed
```

## How the layers fit

| Concern | Where it lives | Owner |
| ----- | ----- | ----- |
| What exists, who owns it, lineage | `catalog/` (registered in DataHub, the metadata source of truth) | Domain owners |
| What the data means: entities, fields, keys, metrics, concepts, constraints | `semantic/ossie/` (Apache Ossie) | Domain owners; ontology stewards for shared concepts |
| Naming, exposure, policy, freshness, bindings, limits, cross-domain edges, operations | `semantic/overlay/` | Domain owners and the platform team |
| Public query surface | `graphql/modules/` | Generated from the overlay in production; hand-written here for review |
| Graph projection and validation | `rdf/` | Generated by the platform compiler in production |

GraphQL naming follows the overlay prefixes (`Party`, `Dep`, `Txn`), which are the PascalCase form of each domain's code, because GraphQL has a flat type namespace. Renaming a Sub-LoB or data product changes the readable path only. IDs, GraphQL type names, and IRIs stay stable.

## Access scenarios (from the sample data)

| Caller | Accounts visible | Notes |
| ----- | ----- | ----- |
| C100 | A1001 (owner), A1002 (owner), A1003 (authorized user) | A1004 is closed and excluded by the default `status: [OPEN]` filter |
| C101 | A1002 (joint owner) | Sees only A1002's balance and activity |
| C102 | A1003 (owner) | CAD account; its transactions are in CAD |
| C103 | A1005 (owner) | Business account |

Holder roles with `balances` and `transactions` access are in [deposit_accounts.overlay.yaml](semantic/overlay/deposit_accounts.overlay.yaml). A `BENEFICIARY` sees neither.

## Run the checks

The Ossie documents are validated with the Apache Ossie validator. Clone [apache/ossie](https://github.com/apache/ossie), install `pyyaml jsonschema sqlglot`, and run from the Ossie repository root:

```sh
python validation/validate.py <reference_sample>/semantic/ossie/models/*.yaml --report
python validation/validate.py <reference_sample>/semantic/ossie/ontology/dummy_bank.ontology.yaml --schema ontology/ontology.json
python validation/validate.py <reference_sample>/semantic/ossie/mappings/*.yaml --schema ontology/mapping.json
```

The rest is checked by this repository's script (`pip install pyyaml graphql-core rdflib pyshacl`):

```sh
python reference_sample/tools/validate_sample.py
```

It composes and builds the GraphQL schema, validates every example query, checks the sample response against its query, validates the CSV data against the SHACL shapes, confirms that seven deliberately broken cases are rejected, and cross-checks IDs, columns, GraphQL names, edges, operations, and ontology IRIs across files.

## What this sample showed about the earlier instructions

These are design findings from building this sample. They are applied in the current instructions.

1. **Ossie semantic models cannot reference one another.** The spec defines no cross-model references, so cross-domain relationships live in the platform overlay as approved edges. The earlier draft should not have described them as Ossie `relationships`.
2. **Ossie has no cross-ontology extension.** This sample keeps shared and domain concepts in one ontology and separates them by IRI prefix (`party`, `dep`, `txn`). The earlier draft's "domain ontologies that extend it" is dropped or marked as an open decision.
3. **Ternary relationships need reification in RDF.** `Account.held_by` has three roles, so the RDF projection uses a `dep:Holding` node.
4. **Ontology `requires` maps to SHACL only partly.** Value-set and range rules map directly (`sh:in`, `sh:minExclusive`). Rules such as "an open account has a current owner" and "transaction currency equals account currency" are authored as SHACL-SPARQL constraints.
5. **Platform checks beyond the Ossie validator are real work.** `tools/validate_sample.py` is a small version of gates 5 to 7 in the v7 validation gates table.
6. **Mapping documents validate today, but the Ossie Python SDK does not parse them yet.** Run the validator on them and do not rely on the SDK round trip for mappings.

## Open questions

* Who approves a change to a shared concept such as `Customer`? The overlay names the enterprise ontology stewards, which the firm must confirm.
* Should balances use a `Money` object in every domain, as here, or a decimal plus currency fields?
* Are pending transactions a separate data product or a status in this one? Here they are out of scope.
