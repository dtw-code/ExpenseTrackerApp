# Local Database Schema

All persistence is local (`sqflite`). There is **one database file**,
`expense_tracker.db`, created under `getDatabasesPath()`. Tables are grouped by
feature, and each feature owns its own data-access class:

| Feature | Tables | Schema owner | Data access | Repository |
| --- | --- | --- | --- | --- |
| Expenses | `expenses`, `category_targets` | `lib/data/expense_db.dart` | `ExpenseDb` | `ExpenseRepository` |
| Borrow / Lend | `people`, `loans` | `lib/data/loan_db.dart` (`LoanDb.createTables`) | `LoanDb` | `LoanRepository` |
| Taxonomy & settings | `expense_groups`, `expense_tags`, `app_settings` | `lib/data/category_db.dart` (`CategoryDb.createTables`) | `CategoryDb` | `CategoryRepository` |
| Recurring money | `recurring_expenses` | `lib/data/recurring_expense_db.dart` (`RecurringExpenseDb.createTables`) | `RecurringExpenseDb` | `RecurringExpenseRepository` |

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
| 6 | `expense_groups`, `expense_tags`, `app_settings` created; `expenses.tag_id` added and backfilled from the old category enum |
| 7 | `recurring_expenses.is_expense` added, so a recurring row can be income |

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
| `tag_id` | TEXT | yes | FK → `expense_tags(tag_id)`. The real category of the expense |
| `category` | TEXT | no | **Legacy.** Held the old fixed enum; now mirrors `tag_id` only to satisfy the original NOT NULL constraint. Nothing reads it |
| `source_type` | TEXT | yes | `sms`, `notification`, or null for manual entries |
| `source_sender` | TEXT | yes | SMS sender / notification package |
| `source_ref` | TEXT | yes | Bank reference pulled from the message |
| `source_sms_ts` | INTEGER | yes | Message timestamp (epoch millis) |
| `source_fingerprint` | TEXT | yes | Hash used to drop duplicate imports |

Indexes:

- `idx_expenses_sms_dedup` on (`source_type`, `source_sender`, `source_sms_ts`, `amount`)
- `idx_expenses_source_fingerprint` on (`source_fingerprint`)
- `idx_expenses_tag` on (`tag_id`)

Model: `Expense` in `lib/models/expense.dart`.

---

## Table: `category_targets` (legacy)

Monthly budget target per old enum category. **No longer written.** Version 6
reads it once to seed the new group budgets and then leaves it alone; it is
kept only so that migration stays repeatable.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `category` | TEXT | no | PRIMARY KEY, old enum name |
| `target` | REAL | no | Monthly budget in rupees |

---

## Table: `expense_groups`

A **subcategory**: the bucket a monthly budget is set on. At most
`kMaxGroups` (5) may exist.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `group_id` | TEXT | no | PRIMARY KEY. Seeded groups use `group_<slug>` |
| `name` | TEXT | no | User-editable label |
| `slug` | TEXT | yes | Which default this group started as (`essentials`, `lifestyle`, `growth`, `others`). A hint only — never branch on it, because the user may rename or repurpose the group |
| `icon_key` | TEXT | yes | Key into `kIconRegistry` |
| `sort_order` | INTEGER | no | Display order |
| `budget` | REAL | no | Monthly budget in rupees for the whole group |

---

## Table: `expense_tags`

A **tag**: what an individual expense is filed under.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `tag_id` | TEXT | no | PRIMARY KEY. Seeded tags use `tag_<slug>` |
| `group_id` | TEXT | no | FK → `expense_groups(group_id)` |
| `name` | TEXT | no | User-editable label |
| `name_key` | TEXT | no | UNIQUE. Normalised name, blocks duplicates |
| `slug` | TEXT | yes | Seed identity, same caveat as the group slug |
| `icon_key` | TEXT | yes | Key into `kIconRegistry` |
| `share_percent` | REAL | no | This tag's share of its group's budget. Rupee target = `group.budget * share / 100` |
| `sort_order` | INTEGER | no | Display order inside the group |
| `is_system` | INTEGER | no | 1 for the `other` tag, which cannot be deleted or dragged |

Index: `idx_tags_group` on (`group_id`).

### Rules

- A tag is deletable only when **no expense references it**, it is not the
  system tag, and it is not the last tag in its group. `CategoryDb
  .getTagUsageCounts()` provides the check.
- Deleting a tag, or moving it to another group, hands its `share_percent`
  back to its former siblings so a group never silently loses allocation.
- Budget targets are **derived, never stored twice**: the rupee figure for a
  tag always comes from its group's budget and its own percentage.
- Allocation above 100% in any group blocks saving; below 100% is allowed and
  reads as an unallocated buffer.

### Default taxonomy

Seeded once, on the version 6 migration:

| Subcategory | Tags |
| --- | --- |
| Essentials | Groceries, Rent & Housing, Bills & Utilities, Transport, Health |
| Lifestyle | Food & Dining, Shopping, Entertainment, Subscriptions, Travel |
| Growth | Education, Work |
| Others | Gifts & Giving, Other *(system)* |

Migration of existing data: `food → Food & Dining`, `travel → Travel`,
`leisure → Entertainment`, `work → Work`; anything else goes to `Other`. Each
old `category_targets` row adds its rupees to the budget of whichever group
now owns the matching tag, and the seeded percentage split is kept.

---

## Table: `app_settings`

Key/value store for app-wide settings.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `key` | TEXT | no | PRIMARY KEY |
| `value` | TEXT | no | Stored as text; parsed by the caller |

Keys in use:

| Key | Meaning |
| --- | --- |
| `monthly_budget` | The user's overall monthly budget, which the sum of group budgets is checked against |
| `taxonomy_revision` | Integer bumped by **every** write that changes a group, a tag or a budget |

### The taxonomy revision

`CategoryDb` bumps `taxonomy_revision` inside each mutation, so no caller can
forget to. `TagCatalog.revision` carries the value it was loaded at, and
`CategoryRepository.currentRevision()` / `isCatalogCurrent(cached)` are
one-row reads for checking a cached copy.

This exists for the finance agent. Because groups and tags are user-editable,
the agent must know the taxonomy before it can reason about spending — but
re-reading and re-sending it every turn is waste. Instead it caches the
catalog with its revision, checks the revision, and only reloads when the
number has moved. The same flag should invalidate any cached analysis, since
moving a tag between subcategories changes what every group total means.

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

Money that moves on a fixed cycle — a bill going out (rent, a utility bill, a
subscription) or money coming in (salary, stipend, rent collected).

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | TEXT | no | PRIMARY KEY, UUID v4 |
| `name` | TEXT | no | Expense name, e.g. "House rent" |
| `amount` | REAL | no | Amount due each cycle, in rupees |
| `due_date` | TEXT | no | ISO-8601 date of the **next** payment |
| `is_pending` | INTEGER | no | 1 = this due date is unpaid, 0 = already paid |
| `is_monthly` | INTEGER | no | 1 = repeats monthly, 0 = repeats weekly |
| `is_expense` | INTEGER | no | 1 = money out, 0 = money in. Added at version 7; existing rows default to 1, which is what they were |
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

### Direction

`is_expense = 0` marks a row as recurring income. Everything else about the
row behaves identically: the same cycle handling, the same roll-forward, the
same day-before reminder (worded "expected" rather than "due"), the same
pending/settled flag (shown as "Received" rather than "Paid").

Income is deliberately **kept out of the dashboard**. Charts, category
targets and every spending figure continue to use the budget the user set in
`app_settings.monthly_budget`; recurring income is reported only on the
recurring screen, and is available to the finance agent for cash-flow and
affordability questions. The budget is a plan the user commits to, so it is
never silently raised because money arrived.

`RecurringSummary` therefore keeps the two directions in separate fields and
never adds them into one total; `estimatedMonthlyNet` is offered as a
reference figure only.

> Loans sit outside budget calculation **entirely**, in both directions.
> Money lent out is not an expense and money repaid is not income: lending
> comes out of savings, not out of the month's spending allowance. The
> `loans` table is a separate book, read for who-owes-what, reminders,
> credit scores and settlement — never for a budget figure. See
> `finance_agent_roadmap.md`.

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
