# ldv-soql-patterns

> Production-proven Large Data Volume SOQL architecture — 100M+ records/day, 85% latency reduction (8s → 1.2s), adopted by 20+ engineers across 3 teams.

[![Salesforce API](https://img.shields.io/badge/Salesforce%20API-v59.0-00A1E0?logo=salesforce&logoColor=white)](https://developer.salesforce.com)
[![Apex Coverage](https://img.shields.io/badge/Apex%20Coverage-%E2%89%A585%25-brightgreen)](#test--docs)
[![License](https://img.shields.io/badge/License-MIT-lightgrey)](LICENSE)

**Author:** [Subi Devasia](https://github.com/subidevasia) — Senior Platform Engineer, Salesforce

---

## Architecture

![LDV SOQL Patterns Architecture](docs/architecture.svg)

## Layers

| # | Layer | Class(es) | Responsibility |
|---|-------|-----------|----------------|
| 1 | **Query** | `SelectiveSoqlPatterns.cls`<br>`LdvQueryOptimizer.cls` | Selective filter construction, bind variable enforcement, governor-limit-aware dynamic SOQL |
| 2 | **Index** | `CustomIndexingStrategy.cls`<br>`SkinnyTableGuide.cls` | Custom index design guidance, skinny table eligibility, selectivity analysis |
| 3 | **Partition** | `DataPartitioningHelper.cls` | Date-range scoping, owner partitioning, chunked DML strategies |
| 4 | **Benchmark** | `LdvBenchmarkRunner.cls`<br>`LDV_Benchmark_Log__c` | CPU/heap/query telemetry, persisted benchmark logs, regression detection |
| 5 | **Test + Docs** | `LdvTestDataFactory.cls`<br>`*Test.cls` | ≥85% Apex coverage, reproducible test data, playbook, benchmark results |

## Quick Start

```bash
git clone https://github.com/subidevasia/ldv-soql-patterns.git
cd ldv-soql-patterns
sf org create scratch -f config/project-scratch-def.json -a ldv-scratch
sf project deploy start --source-dir force-app
```

## Results

| Metric | Before | After |
|--------|--------|-------|
| Avg query latency | 8s | **1.2s** |
| Latency reduction | — | **85%** |
| Daily record volume | 100M+ | 100M+ |
| Adoption | — | 20+ engineers, 3 teams |

## Coding Standards

All classes enforce:

- **Bulkification** — zero SOQL/DML inside loops
- **Bind variables** on every SOQL query — no string concatenation
- **Partial success DML** — `Database.update(records, false)`
- **Governor-limit guards** — `Limits.getQueries()` checked before dynamic SOQL
- **Test isolation** — `Test.startTest()` / `stopTest()` in every test method
- **Coverage floor** — ≥85% on all classes

## Docs

- [Architecture Diagram](docs/architecture.svg)
- [Playbook](docs/playbook.md)
- [Benchmark Results](docs/benchmarks.md)

---

*All patterns are production-tested on Salesforce.com infrastructure running API v59.0.*
