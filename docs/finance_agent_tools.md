# Finance Agent — Tool Specification

Companion to [`finance_agent_plan.md`](finance_agent_plan.md) (what the agent
should be able to do) and [`database_schema.md`](database_schema.md) (what it
reads). This file is the contract: every tool the agent gets, what it takes,
what it returns, and which ones need the user's yes.

Nothing here is implemented yet.

---

## Design rules these tools follow

1. **No raw SQL from the model.** Every tool has typed parameters and maps to
   an existing repository method, so the agent cannot invent a column or read
   outside the schema.
2. **Arithmetic is a tool, never a token.** Anything with a rupee result that
   isn't a straight database total goes through a `calc_*` tool implemented in
   Dart. The model chooses the calculation and explains the result; it never
   performs the sum.
3. **Reads are free, writes are confirmed.** Every `R` tool may be called
   without asking. Every `W` tool returns a **preview** first and only commits
   after the user says yes in chat.
4. **Ids, not names.** Tools take `tag_id`, `person_id`, `trans_id`. Name
   lookup is a separate read, so a near-miss on a name can never silently
   write to the wrong record.
5. **Money is rupees as a double**, matching the schema. Dates are ISO-8601
   (`YYYY-MM-DD` for days). "Today" is resolved by the host, never by the
   model.

Legend: **R** read · **W** write (confirmation required) · **C** pure
calculation (no database access).

---

## 1. Standing context

### `get_snapshot()` — R

The one call that opens a conversation. A compact digest, so routine questions
need no further tool calls and little leaves the device.

Returns: current month spend and budget, spend per subcategory with budget and
percentage used, top five tags by spend, count and total of pending loans
(split by direction), next five obligations with dates, counts of unreviewed
imports and overdue items, average daily spend over 30/90 days, and
`taxonomy_revision`.

### `get_taxonomy(known_revision?)` — R

Groups, tags, budgets, per-tag percentage shares and rupee targets.

Pass the revision from a cached copy and the tool returns
`{ unchanged: true, revision }` instead of the payload. Because the user can
rename groups and move tags, the agent **must** hold a current taxonomy before
reasoning about spending — this is how it does that without re-sending it
every turn. The revision also invalidates cached analysis: moving a tag
between subcategories changes what every group total means.

> `slug` on a seeded group (`essentials`, `lifestyle`, `growth`, `others`) is
> a hint about intent only. The user owns these groups. Never treat the slug
> as a guarantee of what is in them.

---

## 2. Read tools

| Tool | Parameters | Returns |
| --- | --- | --- |
| `query_expenses` | `from`, `to`, `tag_ids?`, `group_ids?`, `text?`, `min_amount?`, `max_amount?`, `source?`, `limit`, `offset` | Matching expenses, newest first, with a total count |
| `aggregate_expenses` | `from`, `to`, `group_by` (`tag`\|`group`\|`month`\|`week`\|`day`\|`source`), `limit?` | Totals, counts and averages per bucket |
| `get_budget_status` | `month?` | Per group and per tag: budget, spent, percent used, pace against day-of-month, projected month-end, and the date a target is forecast to be crossed |
| `get_trends` | `from`, `to`, `granularity` (`day`\|`month`) | Running totals, reusing `trend_calculator.dart` |
| `get_months_with_data` | — | Months that have at least one expense |
| `get_recurring` | `status` (`pending`\|`paid`\|`all`) | Bills with amount, cycle, next due date, last paid, overdue flag |
| `get_loans` | `status`, `person_id?`, `month?` | Borrow/lend records with due dates, days overdue, settled dates |
| `get_people` | — | People with credit scores and outstanding totals |
| `get_person_history` | `person_id` | Every loan with that person, settled and pending, and what moved their score |
| `get_obligations_calendar` | `from`, `to` | Pending recurring bills and loan due dates in one dated list. The running total covers bills only; loan rows are listed for awareness and are never summed into a budget figure |
| `get_unreviewed_imports` | `limit?` | Auto-imported expenses still sitting on the system tag — `source_type IS NOT NULL AND tag_id = 'tag_other'`; no schema change needed |
| `get_duplicate_candidates` | `from`, `to`, `window_minutes?` | Same-amount expenses close together in time, which SMS import makes likely |
| `get_anomalies` | `from`, `to`, `sensitivity?` | Expenses far outside the usual range for their tag, and tags whose monthly total jumped |
| `get_subscription_audit` | — | Recurring bills annualised and ranked, with amount changes over time flagged |

---

## 3. Write tools

Every one returns `{ preview, requires_confirmation: true }` on first call and
commits only when called again with `confirm: true`. Each commit returns an
`action_id` usable with `undo_action`.

### Expenses

| Tool | Parameters | Notes |
| --- | --- | --- |
| `create_expense` | `title`, `amount`, `date`, `tag_id` | Title is required — the SMS parser deliberately does not guess one |
| `create_expenses_bulk` | `items[]` | One confirmation for the whole batch, previewed as a table |
| `update_expense` | `expense_id`, any of `title`, `amount`, `date`, `tag_id` | |
| `delete_expense` | `expense_id` | |
| `retag_expenses` | `expense_ids[]` or a query filter, `tag_id` | Preview shows the count and a sample before applying |

### Recurring bills

| Tool | Parameters |
| --- | --- |
| `create_recurring` | `name`, `amount`, `due_date`, `is_monthly` |
| `update_recurring` | `id`, any of `name`, `amount`, `due_date`, `is_monthly` |
| `mark_recurring_paid` | `id` |
| `mark_recurring_unpaid` | `id` |
| `delete_recurring` | `id` |

Reminders re-sync automatically on every write — the repository already does
this, so no tool has to remember to.

### Borrow / lend

| Tool | Parameters | Notes |
| --- | --- | --- |
| `create_loan` | `person_name`, `amount`, `type` (`borrow`\|`lend`), `due_date` | The person row is created on first use |
| `mark_loan_complete` | `trans_id`, `returned_on?` | |
| `mark_loan_pending` | `trans_id` | Undo of the above |
| `delete_loan` | `trans_id` | |
| `merge_people` | `source_person_id`, `target_person_id` | **Needs new repository code**: re-point loans, then delete the source |

### Taxonomy and budgets

| Tool | Parameters | Notes |
| --- | --- | --- |
| `set_monthly_budget` | `amount` | |
| `set_group_budget` | `group_id`, `amount` | |
| `set_tag_shares` | `group_id`, `shares` map | Rejected if the group goes over 100% |
| `create_tag` | `group_id`, `name`, `icon_key?` | Rejected on a duplicate name |
| `rename_tag` / `rename_group` | `id`, `name` | |
| `move_tag` | `tag_id`, `group_id` | Share returns to the old group's siblings |
| `delete_tag` | `tag_id` | Blocked while any expense uses it, for the system tag, and for the last tag in a group — the tool surfaces the reason |
| `create_group` / `delete_group` | `name` / `group_id` | Maximum of five groups |

### Composite and recovery

| Tool | Parameters | Notes |
| --- | --- | --- |
| `split_expense` | `total`, `tag_id`, `date`, `participants[]`, `payer` | Writes the user's share as an expense and the rest as `lend` records, in one confirmation |
| `undo_action` | `action_id` | **Needs the `agent_actions` table**; without it the agent can only undo by issuing the inverse write |

---

## 4. Calculation tools

Pure Dart, no database writes, deterministic and unit-testable. This is where
every rupee figure in advice comes from.

| Tool | Parameters | Returns |
| --- | --- | --- |
| `calc_safe_to_spend` | `month?`, `scope` (`overall`\|`group_id`) | What is left after committed obligations, divided by days remaining — a per-day figure to stay inside budget |
| `calc_savings_plan` | `goal_amount`, `by_date`, `already_saved?` | Required per day / week / month, days available, and a feasibility verdict against discretionary history |
| `calc_repeat_purchase_cost` | `unit_amount`, `times`, `per` (`day`\|`week`\|`month`) | Cost per week, month and year, and the share of budget it takes |
| `calc_affordability` | `amount`, `when?` | Verdict with the arithmetic: budget left, obligations due before then, resulting shortfall or slack, and `safe_from_date` when the answer is "not yet, but soon". Loans are not an input in either direction |
| `calc_what_if` | `changes[]` (group or tag, percentage or absolute) | Rebuilt monthly figures and the monthly/annual delta |
| `calc_settlement` | `person_ids?` | Netted position per person, and the smallest set of transfers to clear everything |
| `calc_break_even` | `option_a`, `option_b`, `usage` | Which is cheaper and the usage level where they cross |
| `calc_annualise` | `amount`, `cycle` | Weekly/monthly/yearly equivalents, used by the subscription audit |
| `calc_goal_comparison` | `goals[]` | Which is reachable first, and the cost of pursuing several at once |

---

## 5. What the agent can do, and which tools it uses

| Capability | Tools |
| --- | --- |
| "Add 250 for lunch today" | `get_taxonomy` → `create_expense` |
| "Set up my bills" (several at once) | `create_recurring` ×n, one confirmation each |
| "Rahul owes me 500, due Friday" | `create_loan` |
| "Dinner was 2400, split three ways" | `split_expense` |
| Monthly summary and what changed | `get_snapshot`, `aggregate_expenses`, `get_trends` |
| "How do I improve?" | `get_budget_status`, `aggregate_expenses`, `get_subscription_audit`, `calc_what_if` |
| "Phone worth 40k by March" | `calc_savings_plan` + `get_budget_status` for feasibility |
| "Coffee three times a week" | `calc_repeat_purchase_cost` |
| "Can I spend 6k today?" | `calc_affordability`, `get_obligations_calendar` |
| "How much per day for the rest of the month?" | `calc_safe_to_spend` (budget only — loans are not an input) |
| "Who owes me?" | `get_loans`, `get_people` |
| "Settle up with everyone" | `calc_settlement` |
| "Why is Rahul's score 38?" | `get_person_history` |
| Triage auto-imported expenses | `get_unreviewed_imports` → `retag_expenses` / `update_expense` |
| Find duplicate charges | `get_duplicate_candidates` → `delete_expense` |
| Propose a budget | `aggregate_expenses` (3–6 months) → `set_group_budget`, `set_tag_shares` |
| "Reorganise my categories" | `get_taxonomy` → `create_tag`, `move_tag`, `delete_tag` |

---

## 6. What the agent will not do

- **No investment or tax advice.** Budgeting yes; which fund, which stock,
  how to file — declined with the reason.
- **No sending.** It drafts a repayment nudge; the user sends it.
- **No figure without a tool result** behind it. Missing data is answered
  "I don't have that", never estimated.
- **No blending the two books.** Budget answers come from the budget alone.
  Money lent out or repaid is never folded into a spending figure or offered
  as a reason an affordability verdict might change. Loan questions get loan
  answers.
- **No advice on lending capacity.** The app tracks no savings balance, and
  lending comes out of savings, so "can I afford to lend Rs 5,000?" is
  answered by saying the data isn't there — never from the budget.
- **No silent writes.** Including bulk edits, which preview a count and a
  sample first.
- **No assuming a group's meaning** from its name or slug.

---

## 7. Still blocked

| Want | Blocked by | Needed |
| --- | --- | --- |
| `calc_runway`, true surplus, "can I afford it" against real money | No income or balance recorded | `income` table; budget alone gives a ceiling, not cash |
| `undo_action` | No audit trail | `agent_actions` table |
| Partial repayment of a loan | Loans are all-or-nothing | `loan_payments` child table |
| Merchant-level analysis ("how much on Swiggy") | Only free-text titles | `merchant` column, filled by the SMS parser |
| Recurring bills inside spend analysis | Paid bills never reach `expenses` | Write a linked expense row on "Mark Paid" |
| "My Groceries target was lower last month" | Only the current split is stored | Monthly taxonomy snapshot |
| Conversation memory across sessions | Nothing persisted | `agent_messages` table |

---

## 8. Build order

1. `get_snapshot`, `get_taxonomy`, `query_expenses`, `aggregate_expenses`,
   `get_budget_status` — enough for a read-only agent.
2. The `calc_*` set, with unit tests. Useful even before any model is wired
   up, because the app can call them directly.
3. `get_obligations_calendar`, `get_recurring`, `get_loans`, `get_people`.
4. Writes, starting with `create_expense` and `create_recurring`, behind
   confirmation and the audit table.
5. `get_unreviewed_imports` + `retag_expenses` — likely the most-used pair.
6. Composites: `split_expense`, `calc_settlement`, `get_subscription_audit`.
