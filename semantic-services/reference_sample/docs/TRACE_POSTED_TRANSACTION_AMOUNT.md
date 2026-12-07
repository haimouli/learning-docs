# Worked trace: `amount` of a posted transaction

One field followed from the DataHub catalog to the executed query. All values are synthetic.

| Layer | Artifact | Excerpt |
| ----- | ----- | ----- |
| DataHub data product | [posted_transactions.yaml](../catalog/data_products/posted_transactions.yaml) | `urn:li:dataProduct:dp_posted_transactions` in domain `urn:li:domain:dom_transactions` |
| Hierarchy path | [hierarchy.yaml](../catalog/hierarchy.yaml) | `dbk.cb.retail.transactions.posted_transactions`, with stable IDs `bnk_dbk > lob_cb > slob_cb_retail > dom_transactions > dp_posted_transactions` |
| Physical dataset (primary) | [physical_datasets.yaml](../catalog/physical_datasets.yaml) | `urn:li:dataset:(urn:li:dataPlatform:glue,dbk_transactions.posted_transaction,PROD)`, column `amount decimal(18,2)`, classification `confidential` |
| Physical dataset (fallback) | same file | `dbk_txn.core.posted_transaction_v`, column `AMOUNT NUMBER(18,2)` |
| Logical dataset | [logical_datasets.yaml](../catalog/logical_datasets.yaml) | `ld_txn_posted_transaction` binds primary `pd_ice_posted_transaction`, fallback `pd_sf_posted_transaction_v` |
| Ossie semantic model | [posted_transactions.semantic_model.yaml](../semantic/ossie/models/posted_transactions.semantic_model.yaml) | `posted_transaction.amount`, `expression.sql: amount`, `datatype: Decimal` |
| Ossie ontology | [dummy_bank.ontology.yaml](../semantic/ossie/ontology/dummy_bank.ontology.yaml) | `Transaction.amount` relationship to value type `TransactionAmount`, `requires: TransactionAmount > 0`, `iri: txn:amount` |
| Ossie mapping | [posted_transactions.mapping.yaml](../semantic/ossie/mappings/posted_transactions.mapping.yaml) | `relationship: amount`, `concept: TransactionAmount`, `expression: posted_transaction.amount` |
| RDF/OWL | [dummy_bank.ttl](../rdf/dummy_bank.ttl) | `txn:amount a owl:DatatypeProperty ; rdfs:domain txn:Transaction ; rdfs:range xsd:decimal` |
| SHACL | [transactions.shapes.ttl](../rdf/shapes/transactions.shapes.ttl) | `sh:path txn:amount ; sh:minExclusive 0` from the ontology `requires` rule |
| Overlay | [posted_transactions.overlay.yaml](../semantic/overlay/posted_transactions.overlay.yaml) | `amount: {public: amount, classification: confidential, composed_into: Money(currency)}` |
| GraphQL | [transactions.graphql](../graphql/modules/transactions.graphql) | `TxnTransaction.amount: Money!`, where `Money` is `{ amount: Decimal!, currency: CurrencyCode! }` |
| Approved operation | [operations.yaml](../semantic/overlay/operations.yaml) | `txn.transaction.listByAccount` selects `amount`, scoped by `account_id IN (:permitted_account_ids)` |

## OpenSearch document (derived, release-scoped)

Built from the Ossie `ai_context` and the overlay. It carries no customer data.

```json
{
  "release_id": "rel_2026_12_06_001",
  "doc_type": "field",
  "id": "dp_posted_transactions.posted_transaction.amount",
  "concept": "Transaction.amount",
  "iri": "https://data.dummybank.example/ns/transactions#amount",
  "graphql": "TxnTransaction.amount",
  "description": "Positive amount in the transaction currency.",
  "synonyms": ["transaction", "activity", "posting", "payment"],
  "domain": "dom_transactions",
  "classification": "confidential",
  "required_scopes": ["transactions:posted:read"]
}
```

## Scoped SPARQL metadata lookup (Neptune)

Finds the physical binding for a business term. It reads metadata only and never business rows.

```sparql
PREFIX txn: <https://data.dummybank.example/ns/transactions#>
SELECT ?property ?range WHERE {
  VALUES ?property { txn:amount }
  ?property rdfs:domain txn:Transaction ;
            rdfs:range ?range .
}
```

## Executed plan (typed, after authorization)

```json
{
  "operationId": "txn.transaction.listByAccount",
  "args": { "accountId": "A1001", "window": { "from": "2026-11-06", "to": "2026-12-06" }, "first": 5 },
  "serverDerived": { "permitted_account_ids": ["A1001", "A1002", "A1003"] },
  "binding": { "engine": "athena", "physicalDataset": "pd_ice_posted_transaction" },
  "limits": { "timeout_ms": 2500, "row_limit": 100 }
}
```

`permitted_account_ids` is derived from the caller's identity and the holder roles. The caller supplies only `accountId`, and the executor rejects it unless it is in the permitted set.
