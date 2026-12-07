# Naming standards

Conventions for names in this folder and in the design. The reference sample follows them. Where the design leaves a choice open, this file records the one proposed.

## Files and folders

| Kind | Convention | Example |
| ----- | ----- | ----- |
| Documentation (`.md`) | `UPPER_SNAKE_CASE` | `IMPLEMENTATION.md`, `END_TO_END_FLOW.md` |
| Directories | `snake_case` | `reference_sample/`, `sample_data/`, `data_products/` |
| Data, config, and code files | `snake_case`, with a dotted suffix for the artifact kind | `deposit_accounts.overlay.yaml`, `customer_master.semantic_model.yaml`, `cross_domain_edges.yaml` |
| Generated output | Written to `build/`, never committed | `reference_sample/build/schema.graphql` |
| Diagrams | `snake_case.svg`, named for what they show | `c4_l2_containers.svg` |
| Superseded documents | Moved to `archive/`, with the version as a suffix | `archive/SEMANTIC_SERVICES_TUTORIALS_V6.md` |

* The current document has no version in its name. History is in the README's version table.
* Exceptions: the top-level folder keeps the name its owner chose (`semantic-services`), and the future platform repository uses kebab-case folders (`control-plane/`, `query-service/`) following code and repository conventions.

## Stable identifiers

An ID never changes, even if a readable name does. A prefix says what kind of thing it is.

| Prefix | Kind | Example |
| ----- | ----- | ----- |
| `bnk_` | Bank | `bnk_dbk` |
| `lob_` | Line of business | `lob_cb` |
| `slob_` | Sub-LoB, including its LoB code | `slob_cb_retail` |
| `dom_` | Domain | `dom_transactions` |
| `dp_` | Data product | `dp_posted_transactions` |
| `ld_` | Logical dataset, as `ld_<domain code>_<entity>` | `ld_txn_posted_transaction` |
| `pd_` | Physical dataset, with an engine marker (`sf` Snowflake, `ice` Iceberg) | `pd_sf_customer_v` |
| `edge_` | Cross-domain edge | `edge_transaction_to_account` |
| `agg_` | Aggregate | `agg_posted_30d_by_account_currency` |

A readable path (`dbk.cb.retail.transactions.posted_transactions`) is built from slugs and can change in a reorganization. Nothing refers to it.

## Domain codes

Each domain has one short lowercase code, used everywhere a domain is named.

| Domain | Code | IRI prefix | GraphQL prefix | Operation prefix |
| ----- | ----- | ----- | ----- | ----- |
| Party | `party` | `party:` | `Party` | `party.` |
| Deposits | `dep` | `dep:` | `Dep` | `dep.` |
| Transactions | `txn` | `txn:` | `Txn` | `txn.` |

The GraphQL prefix is the PascalCase form of the code. It exists because GraphQL has one flat type namespace. A side effect is names like `TxnTransaction` when the entity name repeats the domain.

## Ossie documents

| Document | Name |
| ----- | ----- |
| Semantic model | The data product's slug: `customer_master`, `deposit_accounts`, `posted_transactions` |
| Mapping | `<model name>_mapping` |
| Ontology | One per ontology. The sample's is `dummy_bank` |
| Concepts | `PascalCase`. Relationships and fields are `snake_case` |

The model, its mapping, its overlay, and its catalog file share the product's slug.

## GraphQL

| Element | Convention | Example |
| ----- | ----- | ----- |
| Types | `<Code><Entity>` in PascalCase | `PartyCustomer`, `DepAccount` |
| Shared types and enums | No prefix | `Money`, `HolderRole` |
| Fields and arguments | `camelCase` | `currentBalance` |
| Root fields | The business term, in full words, with no domain code | `customer`, `depositAccount`, `postedTransactions` |
| Enum values | `UPPER_SNAKE_CASE` | `JOINT_OWNER` |

## Operations

Format: `<domain code>.<entity>.<verb>`, with a singular entity in `snake_case`. Verbs are `getById` or `listBy<Key>`.

| Operation | Meaning |
| ----- | ----- |
| `party.customer.getById` | One customer |
| `dep.account.getById` | One account |
| `dep.account.listByCustomer` | Accounts for a customer |
| `txn.transaction.listByAccount` | Posted transactions for an account |
| `customer360.summary.get` | A use-case composition, named for the use case in place of a domain code |

## APIs

| Plane | Path shape |
| ----- | ----- |
| Control plane | `/control/v1/<resource>` with custom actions as `:verb` |
| Query service | `/graphql`, and `/query/v1/<capability>` for the others (`/query/v1/nl`, `/query/v1/release`) |

## Known gaps

These were reviewed and are not changed yet:

* The registry's database names: the `key` column on `change_request`, singular and plural artifact kinds (`SEMANTIC_MODEL` against `SHAPES`), lowercase environments among uppercase enums, and `SUPERSEDED` used for both a change state and a version status.
* API resource names use plural kebab-case (`semantic-models`), unlike the database's enum names.
