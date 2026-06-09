# sqlc / pgx / time mapping — a clean experiment

Goal: stop trusting explanations (mine, Gemini's, Claude Code's) and **see the
generated Go and the JSON output yourself**, isolating one variable at a time.

The work is split into three tiers by how much setup each needs. **Do them in
order. You can stop after any tier and still have learned the thing that tier
isolates.**

- **Tier 1 — type mapping.** No database, no Docker, no goose, no frontend.
  Just `sqlc generate`. Answers ~80% of your questions.
- **Tier 2 — JSON marshalling.** No database either. A ~15-line `main.go` that
  prints `json.Marshal` output. Answers the "what does this look like to my
  Next.js frontend" question directly.
- **Tier 3 — runtime behavior.** Needs a real Postgres (Docker + goose). Only
  for the questions that are genuinely about runtime: NULL scanning, the
  year-0001 sentinel, `DEFAULT CURRENT_TIMESTAMP`'s clock, memory.

A guiding rule for the whole exercise: **change exactly one thing per
regeneration.** The reason this whole thread got murky is that earlier you
changed spelling AND freshness at once and couldn't tell which mattered. Don't
repeat that. One variable, regenerate, record, revert.

---

## Tier 0 — minimal scaffold (5 minutes)

You need far less than a monorepo. A single Go module is enough for Tiers 1–2.

1. `mkdir sqlc-lab && cd sqlc-lab`
2. `go mod init sqlclab`
3. Install sqlc as a binary (not a dep): `go install github.com/sqlc-dev/sqlc/cmd/sqlc@latest`
   - Confirm: `sqlc version` — **write the version down**. The spelling-match
     theory was version-specific; pinning the version makes your results
     reproducible and lets you trust them.
4. Create three folders: `db/schema/`, `db/queries/`, `internal/store/`.
5. `go get github.com/jackc/pgx/v5` and `go get github.com/google/uuid`
   (needed so the generated code compiles when you reference these types).

Directory shape:

```
sqlc-lab/
  go.mod
  sqlc.yaml
  db/
    schema/   schema.sql   <- you edit this constantly
    queries/  query.sql    <- one trivial query so sqlc emits a model
  internal/
    store/    <- sqlc writes here; you READ the output here
  cmd/
    marshal/  main.go       <- Tier 2 only
```

You need at least one query in `query.sql` or sqlc won't emit row structs for a
table. A trivial `SELECT *` is enough.

---

## Tier 1 — type mapping (no database)

This is the core experiment. The loop is: edit `schema.sql` → `sqlc generate`
→ open `internal/store/models.go` → record the Go type → revert.

### 1A. Establish the baseline: DEFAULT config, no overrides

Start at Chapter 0 — the dumbest sqlc.yaml with **no overrides at all**. This
shows you what sqlc does out of the box, so you can later see exactly what each
override *changes*.

`sqlc.yaml`:
```yaml
version: "2"
sql:
  - engine: "postgresql"
    schema: "db/schema/"
    queries: "db/queries/"
    gen:
      go:
        package: "store"
        out: "internal/store"
        sql_package: "pgx/v5"
```

`db/schema/schema.sql` — the full matrix in one table so one regeneration shows
everything side by side:
```sql
CREATE TABLE matrix (
    id SERIAL PRIMARY KEY,

    -- the type-name axis (all three should resolve identically)
    ts_plain        TIMESTAMP,
    tstz_alias      TIMESTAMPTZ,
    tstz_verbose    TIMESTAMP WITH TIME ZONE,

    -- the NOT NULL axis
    tstz_alias_nn   TIMESTAMPTZ NOT NULL,
    tstz_verbose_nn TIMESTAMP WITH TIME ZONE NOT NULL,

    -- the DEFAULT axis (note: DEFAULT does NOT imply NOT NULL)
    tstz_default    TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP,
    tstz_default_nn TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP NOT NULL,

    -- uuid axis
    uuid_nullable   UUID,
    uuid_nn         UUID NOT NULL
);
```

`db/queries/query.sql`:
```sql
-- name: GetMatrix :one
SELECT * FROM matrix WHERE id = $1;
```

Run `sqlc generate`, open `internal/store/models.go`, and **fill in this table**
(this is the artifact you actually want out of Tier 1):

| schema column            | Go type (default cfg) |
|--------------------------|-----------------------|
| ts_plain                 |                       |
| tstz_alias               |                       |
| tstz_verbose             |                       |
| tstz_alias_nn            |                       |
| tstz_verbose_nn          |                       |
| tstz_default             |                       |
| tstz_default_nn          |                       |
| uuid_nullable            |                       |
| uuid_nn                  |                       |

**Questions this single table answers immediately:**
- Do `tstz_alias` / `tstz_verbose` / `tstz_alias_nn` / `tstz_verbose_nn` differ?
  If alias vs verbose produce **different** types here, the spelling theory is
  real. If identical, it was never the cause (and your earlier "fix" was the
  fresh-regeneration clearing a stale file). **This is the control experiment
  you never ran.**
- What does `DEFAULT` alone do to nullability? (Hint: `DEFAULT` ≠ `NOT NULL`.)
- What's the default (no-override) type for `pgx/v5` — `pgtype.Timestamptz` or
  `time.Time`? for nullable vs NN?

### 1B. Add the unqualified override (reproduce the original bug)

Add to `sqlc.yaml`:
```yaml
        overrides:
          - db_type: "pg_catalog.timestamptz"
            go_type: { import: "time", type: "Time" }
```
Regenerate. Re-fill the table. **Watch which columns change and which don't.**
Expected: only `NOT NULL` columns flip to `time.Time`; nullable ones stay
`pgtype.Timestamptz` (because `time.Time` can't be null). This is the mechanism
that started everything. Confirm it with your eyes.

### 1C. Add the qualified, nullability-aware override (the proposed fix)

Replace the override block with:
```yaml
        overrides:
          - db_type: "pg_catalog.timestamptz"
            nullable: false
            go_type: { import: "time", type: "Time" }
          - db_type: "pg_catalog.timestamptz"
            nullable: true
            go_type: { import: "time", type: "Time", pointer: true }
          - db_type: "uuid"
            go_type: { import: "github.com/google/uuid", type: "UUID" }
          - db_type: "uuid"
            nullable: true
            go_type: { import: "github.com/google/uuid", type: "UUID", pointer: true }
```
Regenerate. Re-fill the table. Confirm: NN → `time.Time`, nullable → `*time.Time`,
and crucially that **alias and verbose now produce identical output** — i.e.
the qualified override makes the spelling question moot regardless of who was
right about it.

### 1D. The UUID nullable question you flagged

In the table above, compare `uuid_nullable` across 1A/1C. Decide what you want a
nullable UUID FK to be: `pgtype.UUID` (with `.Valid`) or `*uuid.UUID` (nil). Same
driver-vs-language-idiom tradeoff as timestamps. Record your choice and why.

**Deliverable for Tier 1:** the filled table at three config stages (1A, 1B, 1C).
That table *is* the answer to the spelling mystery, the NOT NULL mystery, the
DEFAULT mystery, and the override-config question — with zero database.

---

## Tier 2 — JSON marshalling (no database)

This answers the question you said you still don't understand: *what does
`pgtype.Timestamptz` vs `*time.Time` actually look like to a Next.js frontend?*

You do NOT need a frontend or an HTTP server. JSON is JSON — what `json.Marshal`
prints is exactly the bytes Next.js would receive. Construct the structs by hand
and print them.

`cmd/marshal/main.go`:
```go
package main

import (
	"encoding/json"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5/pgtype"
)

type WithPgtype struct {
	DeletedAt pgtype.Timestamptz `json:"deleted_at"`
}
type WithPointer struct {
	DeletedAt *time.Time `json:"deleted_at"`
}

func dump(label string, v any) {
	b, _ := json.Marshal(v)
	fmt.Printf("%-28s %s\n", label, b)
}

func main() {
	now := time.Date(2026, 5, 26, 12, 0, 0, 0, time.UTC)

	// the "present" case
	dump("pgtype present:", WithPgtype{pgtype.Timestamptz{Time: now, Valid: true}})
	dump("pointer present:", WithPointer{&now})

	// the "absent / NULL" case — THIS is the one to stare at
	dump("pgtype absent:", WithPgtype{pgtype.Timestamptz{Valid: false}})
	dump("pointer absent:", WithPointer{nil})
}
```

`go run ./cmd/marshal`. **Record the four output lines verbatim.**

What you're looking for:
- Pointer absent → `"deleted_at":null`. Clean. This is what a JS/TS client
  expects; `deletedAt === null` works directly.
- Pgtype absent → look closely at what it emits. Is it `null`? An object? Does it
  expose the `Valid` field? Whatever it is, *that's* the "JSON contract" point —
  your frontend's TypeScript type for this field is dictated by this output. If
  it's not a clean `null`, your frontend either needs a custom shape or you need
  a custom `MarshalJSON`.
- Pgtype present → does it emit a bare timestamp string, or a wrapped object?

This is the entire "leaks into your HTTP contract" argument, made concrete in
four lines of terminal output. Once you see it you'll never need the prose
explanation again.

(Optional 2B: also marshal the `time.Time` NOT NULL case and the year-0001 zero
value — `WithPointer` but pass `&time.Time{}` — to see the sentinel-date bug
render as `"0001-01-01T00:00:00Z"` in JSON. That's the bug that motivates making
optional timestamps nullable instead of NOT NULL.)

**Deliverable for Tier 2:** the recorded JSON lines + a one-sentence note on what
TypeScript type each would force on the frontend.

---

## Tier 3 — runtime behavior (needs real Postgres)

Only now do you need Docker + a live DB. Everything above was static. This tier
is for claims about what happens *at runtime* that static generation can't show.
Skip it if Tiers 1–2 already satisfied you.

### 3A. Stand up Postgres + goose

- `docker run` a postgres, or a 6-line `docker-compose.yml`. One container.
- goose IS needed here (Tiers 1–2 didn't need it because sqlc reads schema files
  directly; applying migrations to a live DB is a separate job that's goose's).
- Point goose at the same schema and `goose up`.

### 3B. The runtime questions, each as a tiny script

For each, write a few lines, run, **capture the actual log/output**:

1. **NULL scan behavior.** Insert a row leaving a nullable `timestamptz` unset.
   Scan it into (a) a struct using `pgtype.Timestamptz` and (b) one using
   `*time.Time`. Confirm: pgtype → `Valid:false`; pointer → `nil`. Confirm
   neither panics on *scan* (the panic risk is on later *deref*, not scan).

2. **The year-0001 trap, for real.** Try to scan a NULL into a plain `time.Time`
   field (force it with a hand-written struct). Observe whether you get a scan
   error or a silent `0001-01-01`. This settles whether the sentinel bug is a
   crash or a silent-wrong-data bug. (Prediction worth testing: with pgx it's
   more likely a scan error than a silent zero — verify.)

3. **`DEFAULT CURRENT_TIMESTAMP` clock source.** Insert a row WITHOUT supplying
   `created_at` on a `DEFAULT CURRENT_TIMESTAMP` column. Read it back. Compare to
   a row where your Go code supplied `time.Now().UTC()`. Note they come from
   different clocks (DB vs app). This is the "who owns the timestamp" point from
   the start of the thread, made observable.

4. **(Optional) memory / escape analysis.** `go build -gcflags='-m' ./...` and
   grep for whether your `*time.Time` values "escape to heap". This directly
   tests the "pointers always allocate" belief — you'll likely see it's
   situational, not guaranteed. Low priority; it's a lower-layer curiosity, not a
   decision driver at this scale.

**Deliverable for Tier 3:** captured output for 1–3 (and 4 if curious).

---

## What you'll be able to state as fact afterward

By the end you should be able to answer, from your own recorded output rather
than anyone's explanation:

1. Do `TIMESTAMPTZ` / `TIMESTAMP WITH TIME ZONE` produce different Go? (1A)
2. What makes a column map to `pgtype` vs `time.Time` vs `*time.Time`? (1A–1C)
3. What does `DEFAULT` do to nullability, and is it the same as `NOT NULL`? (1A)
4. Exactly what JSON each null-handling approach sends the frontend? (Tier 2)
5. Is the "nil pointer crashes the server" claim about scan-time or deref-time,
   and is it a crash or silent bad data? (3B-1, 3B-2)
6. Where does `DEFAULT CURRENT_TIMESTAMP` read its clock? (3B-3)
7. Do pointers actually heap-allocate here? (3B-4)

## Things NOT to include (scope discipline)

- **No Next.js.** The JSON contract is fully visible in Tier 2's marshal output.
  A frontend would only re-display bytes you've already printed.
- **No UI / styling.** Irrelevant to every question.
- **No auth, no real KYC logic, no multiple tables** beyond the one `matrix`
  table (plus maybe one FK table if you want to test nullable UUID FKs).
- **No Docker until Tier 3.** Tiers 1–2 are the high-value/low-cost core.

## Suggested order of attack

Do 1A first. Genuinely — just 1A. The single filled table from 1A may already
dissolve most of your confusion (especially the alias-vs-verbose control). Then
2 (the JSON print) because it's cheap and it's your biggest current unknown.
Only spin up Docker for Tier 3 if you still have runtime questions after that.
