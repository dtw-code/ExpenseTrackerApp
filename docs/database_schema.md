# Local Database Schema

All persistence is local (`sqflite`). There is **one database file**,
`expense_tracker.db`, created under `getDatabasesPath()`. Tables are grouped by
feature, and each feature owns its own data-access class:

| Feature | Tables | Schema owner | Data access | Repository |
| --- | --- | --- | --- | --- |
| Expenses | `expenses`, `category_targets` | `lib/data/expense_db.dart` | `ExpenseDb` | `ExpenseRepository` |
| Borrow / Lend | `people`, `loans` | `lib/data/loan_db.dart` (`LoanDb.createTables`) | `LoanDb` | `LoanRepository` |

A single file (and therefore a single connection and migration path) is used so
the two feature areas can never drift out of sync and can be queried together
later. `ExpenseDb` owns the `openDatabase` call and delegates creation of the
borrow/lend tables to `LoanDb.createTables` during the version 4 migration.

Dates are stored as **ISO-8601 strings** (`DateTime.toIso8601String()`), which
sort correctly as text and allow `substr(date, 1, 7)` month grouping.
Ids are **UUID v4 strings** (`uuid` package).

---

## Database versions

| Version | Change |
| --- | --- |
| 1 | `expenses` table created |
| 2 | `category_targets` table created |
| 3 | SMS/notification auto-import columns + dedup indexes added to `expenses` |
| 4 | `people` and `loans` tables created (borrow/lend feature) |

Migrations are additive and idempotent: `onCreate` runs every `_createVn` in
order, and `onUpgrade` runs only the ones past `oldVersion`. When adding a
table, bump `_dbVersion` in `lib/data/expense_db.dart` and add a matching
`_createVn`.

---

## Table: `expenses`

One recorded expense.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | TEXT | no | PRIMARY KEY, UUID v4 |
| `title` | TEXT | no | Free text, max 50 chars in the UI |
| `amount` | REAL | no | Positive amount in rupees |
| `date` | TEXT | no | ISO-8601 date of the expense |
| `category` | TEXT | no | `Category` enum name: `food`, `travel`, `leisure`, `work` |
| `source_type` | TEXT | yes | `sms`, `notification`, or null for manual entries |
| `source_sender` | TEXT | yes | SMS sender / notification package |
| `source_ref` | TEXT | yes | Bank reference pulled from the message |
| `source_sms_ts` | INTEGER | yes | Message timestamp (epoch millis) |
| `source_fingerprint` | TEXT | yes | Hash used to drop duplicate imports |

Indexes:

- `idx_expenses_sms_dedup` on (`source_type`, `source_sender`, `source_sms_ts`, `amount`)
- `idx_expenses_source_fingerprint` on (`source_fingerprint`)

Model: `Expense` in `lib/models/expense.dart`.

---

## Table: `category_targets`

Monthly budget target per category.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `category` | TEXT | no | PRIMARY KEY, `Category` enum name |
| `target` | REAL | no | Monthly budget in rupees |

Written with `ConflictAlgorithm.replace`, so saving is an upsert.

---

## Table: `people`

A counterparty in a borrow/lend transaction.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `person_id` | TEXT | no | PRIMARY KEY, UUID v4 |
| `name` | TEXT | no | Name as typed by the user |
| `name_key` | TEXT | no | UNIQUE. Normalised `name` (trimmed, lower-cased, whitespace collapsed) used for duplicate detection |
| `credit_score` | INTEGER | no | 0–100, default 50 |

Model: `Person` in `lib/models/person.dart`.

People are created implicitly: `LoanDb.ensurePerson(name)` looks up `name_key`
and inserts a new row only when no match exists, so repeated transactions with
the same person reuse one `person_id`.

### Credit score rule

Recomputed from scratch (never incremented in place) by `LoanDb.scoreFor`,
starting at 50 and clamped to 0–100. Only `lend` transactions count, because
those are the ones where the other person owed the user money and therefore say
something about *their* reliability:

- settled on or before the due date: **+5**
- settled late: **−5 − min(daysLate, 15)**
- still pending and past the due date: **−min(daysOverdue, 15)**

`LoanRepository.loadBoard` recomputes every score before reading, so overdue
pending items keep the scores current without a background job.

---

## Table: `loans`

One borrow/lend transaction.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `trans_id` | TEXT | no | PRIMARY KEY, UUID v4 |
| `person_id` | TEXT | no | FK → `people(person_id)` |
| `person_name` | TEXT | no | Denormalised copy, so a card renders without a join |
| `amount` | REAL | no | Positive amount in rupees |
| `type` | TEXT | no | `LoanType` enum name: `borrow` (user owes) or `lend` (user is owed) |
| `due_date` | TEXT | no | ISO-8601. Defaults to creation + 7 days (`kDefaultLoanTerm`) |
| `actual_return_date` | TEXT | yes | ISO-8601 when settled; **null means pending** |
| `created_at` | TEXT | no | ISO-8601 creation timestamp; drives the month filter |

Indexes:

- `idx_loans_person` on (`person_id`)
- `idx_loans_pending` on (`actual_return_date`, `due_date`)
- `idx_loans_created` on (`created_at`)

Model: `Loan` in `lib/models/loan.dart`.

### Conventions

- **Pending vs past** is `actual_return_date IS NULL` vs `IS NOT NULL`. There is
  no separate status column, so a transaction can be reopened (undo of "Mark
  Complete") by clearing the column.
- **Overdue** is derived, not stored: pending and `due_date` earlier than today
  at day granularity.
- The month filter groups on `created_at`, matching how `expenses` groups on
  `date` via `substr(..., 1, 7)`.
- Deleting a transaction leaves its `people` row in place, so history and credit
  score survive; `LoanDb.deleteOrphanPeople()` can clean up on demand.

---

## Adding a new table

1. Add a `createTables` (or equivalent) static method in the feature's own
   `lib/data/<feature>_db.dart`.
2. Bump `_dbVersion` in `lib/data/expense_db.dart` and add `_createVn` that
   calls it, wiring it into both `onCreate` and `onUpgrade`.
3. Use `CREATE TABLE IF NOT EXISTS` / `CREATE INDEX IF NOT EXISTS` so the
   migration is safe to re-run.
4. Store dates as ISO-8601 strings and ids as UUID v4 for consistency.
5. Document the table in this file.
