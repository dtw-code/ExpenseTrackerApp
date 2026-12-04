# Finance Agent — Capability Plan

Planning document. No implementation yet.

The agent reads the local sqflite database (see
[`database_schema.md`](database_schema.md)) and calls tools to record and
settle transactions. This file lists what it should be able to do, what it
must refuse, and what the current data model cannot support yet.

---

> **Build order lives in [`finance_agent_roadmap.md`](finance_agent_roadmap.md)**,
> which also records the settled decisions: budget is the yardstick, cash is
> used only for feasibility questions, income is recurring-only, and loan
> repayments count as neither income nor available cash.

> **Update (schema v6).** Two blockers below are now resolved: the app has an
> overall monthly budget (`app_settings.monthly_budget`) and a user-editable
> two-level taxonomy (subcategories with per-tag percentage targets). What
> remains open is income, and the fact that subcategory names are user-owned,
> so the agent must read the taxonomy rather than assume it. See
> `database_schema.md`.

## 0. The blocker to settle first: there is no income

Half of the planned capabilities are savings questions — "how much do I need to
put aside every day for X". Today the app stores **only outflow**. Without a
ceiling, the agent can answer "you spend Rs 420/day on average" but not "you can
afford Rs 300/day". It would have to ask the user for their income on every
such question, or quietly invent one.

Options, cheapest first:

1. ~~**Monthly budget ceiling**~~ — **done in v6**: `app_settings
   .monthly_budget`, plus a budget per subcategory and a percentage target per
   tag. Safe-to-spend, goal feasibility and overspend warnings can all be
   answered against the budget now.
2. **Income table** — dated income entries (salary, freelance, refunds),
   recurring like bills. Gives real surplus = income − spend per month.
3. **Balance / account tracking** — opening balance + every in and out. The
   only version that can answer "can I afford this right now".

Recommendation: **option 1 now, option 2 soon**. Everything below marked
**[needs income]** depends on it.

---

## 1. Recording and editing (write tools)

Mutations the agent performs on the user's behalf. Every one needs a
confirmation step (§7).

### Expenses
- `create_expense` — from natural language: "spent 250 on lunch yesterday"
  → amount, date, category, title. Handles relative dates and multiple
  expenses in one sentence.
- `update_expense` / `delete_expense` — "that coffee was 180 not 150".
- `recategorize` in bulk — "everything from Swiggy is food", with a preview of
  how many rows change.
- `split_expense` — "dinner was 2400, split with Rahul and Priya" → one expense
  of the user's share plus two `lend` entries. Cross-feature; high value.
- **Triage auto-imports** — SMS/notification imports land with a guessed title
  and no real category. The agent can walk the user through the unreviewed
  ones, propose categories, and apply them in one batch.

### Recurring bills
- `create_recurring` — "rent 12000 on the 5th every month", including parsing
  weekly vs monthly and the first due date.
- `mark_paid` / `mark_unpaid`, `update_recurring`, `delete_recurring`.
- **Pause / resume** a subscription (not in the schema yet — see §8).
- Bulk entry: "set up my bills — rent 12000 on the 5th, wifi 800 on the 2nd,
  Netflix 199 on the 15th" in one turn.

### Borrow / lend
- `create_loan` (borrow or lend), `mark_complete`, `delete_loan`.
- **Partial repayment** — "Rahul paid back 300 of the 500" (not supported
  yet — §8).
- `rename_person` / `merge_people` — cleaning up "Rahul" vs "rahul k".
- `write_off` a lend that will never come back, distinct from marking it paid,
  so the credit score reflects reality.

### Budgets
- `set_category_target`, and a `propose_targets` flow where the agent suggests
  realistic per-category budgets from the last 3–6 months rather than asking
  the user to guess.

---

## 2. Reading and querying (read tools)

These should be **structured tools, not raw SQL from the model**, so the agent
cannot hallucinate a column or wander outside the schema.

- `query_expenses(from, to, category?, text?, min?, max?)`
- `aggregate_expenses(group_by: category | month | week | day, range)`
- `get_category_targets()` and current pace against them
- `get_trends(range)` — reuse `trend_calculator.dart`
- `get_pending_loans()`, `get_loans_for_person(id)`, `get_person(id)` with
  credit score
- `get_recurring_schedule(range)` — what is due and when
- **`get_obligations_calendar(from, to)`** — the single most useful read:
  merges pending recurring bills and loan due dates into one dated list of
  money that must move. Nearly every planning answer needs it.
- `get_snapshot()` — a compact summary (this month's spend by category,
  targets, pending dues, upcoming bills, averages) injected at the start of a
  conversation so routine questions need no further tool calls.

---

## 3. Analysis and advice

### Summaries
- Period summary (day / week / month / custom) written as prose, not a table
  dump: what changed versus the previous period, and which two or three
  categories actually drove the change.
- Month-end close: the month in review plus a concrete plan for the next one.
- Year in review.

### Improvement
- **Ranked, costed suggestions.** Not "spend less on food" but "you ordered in
  14 times for Rs 4,200; cooking on 7 of those nights saves about Rs 1,900 a
  month". Every suggestion carries a rupee figure and the rows it came from.
- Subscription audit: every recurring bill, annualised, sorted by cost, with
  the ones that look dormant flagged. Rs 199/month is Rs 2,388/year — saying
  so changes decisions.
- Price-creep detection: a recurring bill whose amount was edited upward, or a
  merchant whose average ticket is climbing.
- Category drift: "leisure has grown every month for four months".

### Detection and alerts
- Anomalies: an expense far outside the usual range for its category.
- Likely duplicates: same amount, same merchant, within a few minutes —
  especially relevant with SMS auto-import running.
- Target breach forecast: "at the current pace Food crosses its target on the
  22nd" — the existing projection logic, but per category and conversational.
- Forgotten bill: a recurring entry that has been pending past its due date.
- Unusual quiet: no expenses recorded for several days, which usually means
  the user stopped logging, not that they stopped spending.

---

## 4. Planning and goals

This is the user's bullets 4 and 5, generalised.

- **Target purchase** — "I want a Rs 40,000 phone by March". Returns required
  daily/weekly saving, whether that is realistic against actual discretionary
  history, and which categories to trim by how much to get there.
  **[needs income]** for the feasibility half.
- **Repeat-purchase cost** — "coffee 3× a week at 120" → Rs 1,560/month,
  Rs 18,720/year, and what share of the budget that is. Also in reverse:
  "if I cut it to once a week I free up Rs 1,040/month".
- **Safe-to-spend** — "how much can I spend per day for the rest of the month
  and still hit my targets?", with upcoming bills and loan repayments already
  subtracted. **[needs income]** to be more than target-relative.
- **Affordability check** — "can I buy this Rs 6,000 thing today?" Answer
  grounded in: what is left this month, what is already committed, what is
  owed out.
- **What-if** — "if I cut leisure 30%, when can I afford X?" and the inverse,
  "what breaks if I buy X now?".
- **Goal comparison** — two or three goals, which is reachable first, what it
  costs to pursue both.
- **Break-even** — annual versus monthly plan given actual usage; buying versus
  a subscription.
- **Emergency fund / runway** — "how long could I cover my fixed bills with
  nothing coming in?" **[needs income]**

---

## 5. People, debts and credit

- Aging report on money lent out: who, how much, how late.
- **Netting** — "you owe Priya 500 and she owes you 300; settle for 200".
  Across several people this is a small optimisation problem and a genuinely
  useful answer.
- Draft a polite nudge message for an overdue lend, for the user to send.
  The agent drafts; the user sends. The agent never sends.
- Explain a credit score: which transactions moved it and by how much.
- Risk flag before lending again to someone with a poor history.
- Exposure: "Rs 8,000 is out on loan, about 40% of what you spend in a month".

---

## 6. Proactive behaviour

What separates an agent from a chat box. The app already has
`flutter_local_notifications` and two reminder services to build on.

- Morning digest: what is due today, what is left to spend this week.
- Weekly review notification with one concrete suggestion.
- Due-date nudges for **loans**, matching the ones recurring bills already get.
- Breach alerts when a category target is about to be crossed.
- Post-import prompt: "3 expenses were auto-imported and need a category".
- Month-end close prompt.

Each of these should be individually switchable. A finance app that nags gets
uninstalled.

---

## 7. Rules the agent must follow

These are requirements, not polish. A finance agent that is confidently wrong
is worse than no agent.

1. **Arithmetic belongs in tools, not in tokens.** Every rupee figure comes
   from a deterministic Dart calculator the model calls — savings-per-day,
   projections, netting, annualisation. The model decides *which* calculation
   and explains the result; it never does the sum itself.
2. **No figure without a source.** Every number in an answer traces to a tool
   result. If the data is not there, the answer is "I don't have that", not an
   estimate.
3. **Confirm before writing.** Show the exact record to be created, changed or
   deleted and wait for a yes. Bulk operations show a count and a sample first.
4. **Everything is undoable.** Reuse the existing `UndoSnackBar` pattern, and
   add an `agent_actions` audit table recording every mutation with enough
   information to reverse it.
5. **Idempotency.** A retried or repeated message must not create the expense
   twice.
6. **No investment or tax advice.** Budgeting, yes. "Should I buy this stock",
   "is this fund good", "how do I file this" — decline and say why. This is
   a hard line, not a tone preference.
7. **Be honest about bad news.** If a goal is not reachable, say so with the
   number, rather than producing an encouraging but impossible plan.
8. **Privacy.** Decide explicitly what leaves the device (§9). Personal finance
   data is the most sensitive thing most people own.

---

## 8. Schema gaps the agent will expose

The agent's quality is capped by the data model. Each of these turns a whole
class of question from unanswerable into answerable.

| Gap | Blocks | Fix |
| --- | --- | --- |
| No income or budget ceiling | Every savings and affordability question | Budget setting, then an `income` table |
| ~~Only 4 categories~~ | **Done in v6** | `expense_groups` + `expense_tags`, user-editable |
| Subcategory names are user-owned | The agent cannot assume "Essentials" means essentials | Cache the taxonomy and re-read only when `app_settings.taxonomy_revision` changes (**done in v6**); use `slug` as a hint, never a rule; ask when a grouping looks surprising |
| No per-tag budget history | "Your Groceries target was lower last month" is unanswerable — only the current split is stored | Snapshot the taxonomy monthly if historical budget comparison is wanted |
| Recurring bills never reach the `expenses` table | Rent is invisible in totals, trends and charts | On "Mark Paid", write a linked expense row |
| No merchant or tag field | "How much on Swiggy this month" relies on title text matching | `merchant` column, populated by the SMS parser |
| Loans are all-or-nothing | Partial repayment, the common real case | `loan_payments` child table |
| No pause state on recurring bills | Seasonal or suspended subscriptions | `is_active` column |
| No savings goals stored | Goals are recomputed from scratch each conversation; no progress tracking | `goals` table |
| No agent audit trail | Undo, trust, debugging | `agent_actions` table |
| No conversation history | Follow-up questions lose context between sessions | `agent_messages` table |

---

## 9. Architecture decisions to make

Open questions, flagged now because they shape everything above.

- **Where the model runs.** Calling the Claude API from the app means an API
  key has to live somewhere — shipping one in the APK exposes it, so this
  needs a small proxy the app talks to, or the user supplying their own key.
- **What leaves the device.** Sending a compact aggregated snapshot (totals by
  category, counts, due dates) rather than raw rows keeps individual
  transactions local and cuts token cost sharply. Raw rows should only go out
  when a question genuinely needs them, and the user should be able to see
  what was sent.
- **Model choice and cost.** A small fast model handles parsing and routine
  lookups; a larger one handles planning and advice. Per-conversation token
  budget, with prompt caching on the snapshot.
- **Offline behaviour.** Recording an expense by voice or text should still
  work with no network, falling back to the existing forms. Analysis can
  require connectivity; data entry should not.
- **Tool surface.** Structured tools with typed parameters, never raw SQL from
  the model. Read tools and write tools separated, with write tools gated
  behind confirmation.

---

## 10. Suggested order of work

1. Budget ceiling, user categories, recurring-to-expense linking — the data
   fixes that unblock good answers.
2. Read tools + snapshot + deterministic calculators. Useful on their own,
   even behind a plain UI.
3. Conversational read-only agent: summaries, queries, planning questions.
   No writes, so nothing can go wrong while the prompting is tuned.
4. Write tools with confirmation and the audit table: create expense, create
   bill, create and settle dues.
5. Proactive layer: digests, alerts, nudges.
6. The cross-feature extras: splitting, netting, subscription audit.
