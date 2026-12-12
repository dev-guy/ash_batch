# AshBatch: how it works

Four diagrams for the finished AshBatch spike. Each batch targets one existing Ash update or destroy action. Membership comes from explicit record references, never a filter or query. Reads are scoped to the batch owner and tenant.

## 1. Architecture

The app submits an explicit selection and polls AshBatch for progress. Oban runs the existing Ash action; the browser doesn’t drive the loop.

```mermaid
flowchart TB
    UI["React app"] -->|"Selected record references, submit, poll"| RPC["AshTypescript RPC"]
    RPC --> API["AshBatch<br/>Batch and BatchItem"]
    API -->|"Save membership and outcomes"| DB[("PostgreSQL")]
    API -->|"Schedule submitted work"| Q["Oban"]
    Q --> W["AshBatch worker"]
    W -->|"Resolve by key and authorize"| A["Existing Ash action<br/>e.g. Todo destroy"]
    W -->|"Record outcome via Ash"| API
```

## 2. From selection to a durable result

The verified example selects two to-dos by composite key. Both saved titles are still available in the results after the rows are deleted; the unselected to-do is untouched.

```mermaid
sequenceDiagram
    actor U as User
    participant R as React and AshTypescript
    participant B as AshBatch
    participant W as Oban worker
    participant T as Todo resource

    U->>R: Select two to-dos
    R->>B: Create draft and add selected references
    B->>T: Resolve records in the actor and tenant context
    B->>B: Save canonical keys and selected display fields
    R->>B: Submit draft
    B->>B: Freeze membership and enqueue first job in one commit
    B-->>R: Submitted batch
    loop For each selected item
        W->>B: Claim item and mark execution started
        Note over W,T: Transactional success path for this local delete
        W->>T: Re-read by key and run authorized destroy
        T-->>W: Success
        W->>B: Record outcome with claim token
        B->>B: Commit deletion, item and attempt together
    end
    R->>B: Poll counts and request a page of results
    B-->>R: Two successes with saved titles
```

## 3. What a batch stores

This is a conceptual model, not a database schema. The key identifies the target for execution. The snapshot describes it afterward without needing to read a deleted row.

```mermaid
flowchart TB
    B["Batch<br/>One resource and action<br/>Shared inputs, actor and tenant context"]
    I["Batch item<br/>One explicitly selected record<br/>Status and outcome"]
    K["Canonical key<br/>All primary-key parts"]
    S["Optional display snapshot<br/>Allowlisted fields, e.g. title"]
    A["Attempt<br/>Claim token and execution outcome"]
    B -->|"Contains many"| I
    I -->|"Find the record"| K
    I -->|"Describe the result"| S
    I -->|"Track each attempt"| A
```

## 4. Worker crash and recovery

The watchdog can requeue an expired claim that never started (up to twice). If the execution-start marker was written but no outcome was recorded, the item remains `unknown`. This is conservative even for a local action configured to commit its mutation and success record together.

```mermaid
flowchart TB
    C["Worker interrupted"] --> D{"Outcome already recorded?"}
    D -->|"Yes"| K["Keep recorded outcome"]
    D -->|"No"| S{"Execution marked started?"}
    S -->|"No"| R["Eligible to requeue<br/>Up to two recoveries"]
    S -->|"Yes"| U["Mark item unknown"]
    U --> N["Do not replay automatically"]
    classDef caution fill:#fff1d1,stroke:#a55a16,color:#44250e
    class U,N caution
```
