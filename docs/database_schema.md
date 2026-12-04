# Local Database Schema

All persistence is local (`sqflite`). There is **one database file**,
`expense_tracker.db`, created under `getDatabasesPath()`. Tables are grouped by
feature, and each feature owns its own data-access class:

| Feature | Tables | Schema owner | Data access | Repository |
| --- | --- | --- | --- | --- |
| Expenses | `expenses`, `category_targets` | `lib/data/expense_db.dart` | `ExpenseDb` | `ExpenseRepository` |
| Borrow / Lend | `people`, `loans` | `lib/data/loan_db.dart` (`LoanDb.createTables`) | `LoanDb` | `LoanRepository` |
| Recurring bills | `recurring_expenses` | `lib/data/recurring_expense_db.dart` (`RecurringExpenseDb.createTables`) | `RecurringExpenseDb` | `RecurringExpenseRepository` |

A single file (and therefore a single connection and migration path) is used so
the feature areas can never drift out of sync and can be queried together
later. `ExpenseDb` owns the `openDatabase` call and delegates creation of each
feature's tables to that feature's own `createTables` during its migration
step.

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
| 5 | `recurring_expenses` table created (recurring bills feature) |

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

## Table: `recurring_expenses`

A bill that repeats on a fixed cycle: rent, a utility bill, a subscription.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | TEXT | no | PRIMARY KEY, UUID v4 |
| `name` | TEXT | no | Expense name, e.g. "House rent" |
| `amount` | REAL | no | Amount due each cycle, in rupees |
| `due_date` | TEXT | no | ISO-8601 date of the **next** payment |
| `is_pending` | INTEGER | no | 1 = this due date is unpaid, 0 = already paid |
| `is_monthly` | INTEGER | no | 1 = repeats monthly, 0 = repeats weekly |
| `created_at` | TEXT | no | ISO-8601 creation timestamp |
| `last_paid_date` | TEXT | yes | ISO-8601 of the most recent "Mark Paid" |

Index: `idx_recurring_due` on (`is_pending`, `due_date`).

Model: `RecurringExpense` in `lib/models/recurring_expense.dart`.

### Cycle handling

`due_date` always points at the next payment, so there is no separate
"day of month" / "weekday" column — the cadence is read off the date itself
(`scheduleLabel` renders "Every month on the 5th" or "Every week on Friday").

- **Mark Paid** sets `is_pending = 0` and stamps `last_paid_date`; the entry
  keeps showing the date it was paid for.
- Once a paid `due_date` falls into the past, `RecurringExpense.rolledForward()`
  advances it one cycle (repeatedly, if the app was closed for a while) and
  flips `is_pending` back to 1. This runs in
  `RecurringExpenseRepository.loadBoard` and at app start, so no background job
  is needed.
- Monthly advance keeps the day of the month and clamps to the last day of
  shorter months, so a bill due on the 31st falls on the 30th (or 28th/29th)
  and then returns to the 31st.

### Reminders

`RecurringReminderService` schedules one local notification per pending entry
at **09:00 on the day before** `due_date`, using the notification id
`20000 + (id.hashCode.abs() % 20000)`. The whole 20000–39999 id range belongs to
this service, and every write re-cancels and re-schedules that range, so edits,
payments and deletions can never leave a stale reminder. The 9 PM
"no expense today" reminder keeps its own id (9001) outside this range.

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
