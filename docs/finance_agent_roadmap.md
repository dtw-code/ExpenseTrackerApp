# Finance Agent — Build Roadmap

Step-by-step plan from where the code stands today to a working finance
agent. Companions: [`finance_agent_plan.md`](finance_agent_plan.md) (what the
agent should do), [`finance_agent_tools.md`](finance_agent_tools.md) (the tool
contract), [`database_schema.md`](database_schema.md) (what exists).

Each checkpoint has a **goal**, the **work**, and **exit criteria** that can be
checked before moving on. Checkpoints are ordered so that nothing is built on
something unverified, and so the agent can never make a change that cannot be
undone.

---

## Decisions already taken

Recorded here so later work does not re-open them.

| Decision | Consequence |
| --- | --- |
| **Budget is the yardstick.** Every monitoring figure — dashboard, charts, targets, summaries, "am I overspending" — uses `app_settings.monthly_budget` and the per-subcategory budgets. Income never raises it | The user's plan stays the plan. The agent reports against what they committed to, not against what happened to arrive |
| **Cash enters only for feasibility questions** — "can I afford X", "when can I buy Y", "will I reach the 30th". When it does, the agent says so explicitly in the answer | Same question always gets the same answer; income is never consulted conditionally on how much has been spent |
| **Income is recurring-only for now** — rows in `recurring_expenses` with `is_expense = 0`. No separate table | Salary and stipends are covered by a one-time setup. One-off income (freelance, refunds) is out of scope; §C2 specs the table for when it is wanted |
| **Loan repayments are not cash inflow** — not income, and not counted in available cash either | Cash figures stay conservative. The resulting blind spot is handled by disclosure rather than by counting the money: see **Excluded inflows** below |
| **Exclude uncertain inflows; include every certain outflow** | Money the user owes on a `borrow` always counts against them; money owed *to* them never counts for them. Both errors lean the same way, so available cash is never overstated |
| **Arithmetic is a tool, never a token** | Every rupee figure in an answer comes from Dart, not from the model |
| **Writes are previewed and logged** | Nothing the agent does is irreversible or untraceable |

### Excluded inflows: disclose, never count

A bare "no, you can't afford it" hides information the user already has, and
that is a different mistake from inflating the total. Any calculation that
leaves an expected inflow out must therefore return it, and the agent must
say it out loud.

An affordability answer has three parts:

1. **The verdict**, computed with repayments excluded. The rule is unchanged.
2. **The excluded money, named**: who owes it, how much, when it is due, and
   that person's credit score — the score exists exactly to say how much a
   prediction about a person is worth.
3. **A "safe from" date**: the first date the purchase works if the expected
   money arrives. Affordability is rarely genuinely binary, and "not today,
   but from the 18th" is far more useful than "no".

> No — you would be about Rs 1,200 short. Not counted: Rahul owes Rs 3,000,
> due the 18th, though his credit score is 38 and he has settled late before.
> If it arrives you would be Rs 1,800 clear, so this works from the 18th.

Explicitly rejected alternatives:

- **A setting** ("count expected repayments: on/off") — buries a judgement
  the agent can make transparently in one sentence, and makes some answers
  silently wrong whichever way it is set.
- **An automatic credit-score threshold** — any cutoff is arbitrary and the
  user cannot see why one repayment counted and another did not. Show the
  score; never gate on it.
- **Counting inflows at a discount** (say 60%) — produces a number nobody can
  interpret, wrong in both directions at once.

The structural remedy is to shrink the window rather than fill it: this only
bites for *pending* lends, so the due-date nudge in C10 ("did Rahul pay you
back?") removes cases rather than papering over them.

---

## C0 — Where we are

Shipped: schema version 7; expenses with a user-editable two-level taxonomy
(subcategories with per-tag percentage budgets, revision-flagged); recurring
money in both directions with day-before reminders; borrow/lend with credit
scores; SMS and notification auto-import; bottom-nav shell with a settings
area.

**Known risk carried into C1:** the version 6 and 7 migrations have only been
type-checked. Neither has been run against a real database. *Closed by C1.*

---

## C1 — Make the foundation verifiable — **done**

**Goal.** Stop carrying unverified migrations, and make every later schema
change testable without a device.

**Work**
1. Give `ExpenseDb` an injectable database path and factory, so it can be
   opened by a test instead of only through `getDatabasesPath()`.
2. Add `sqflite_common_ffi` as a dev dependency.
3. Migration tests: build a v5-shaped database with legacy rows, open it at
   the current version, assert every expense has a valid `tag_id`, old
   targets landed as group budgets, and `is_expense` defaults to 1.
4. Run the app on a device or emulator once, through a real upgrade.

**Exit criteria**
- Migration tests pass from v1, v5, v6 and v7 starting points. ✅
  [`test/data/migration_test.dart`](../test/data/migration_test.dart), six
  tests, run with `flutter test`.
- The app launches on a device with pre-existing data intact. ✅ A
  version 6 database was staged onto an emulator and opened by the app: it
  came back at version 7, the existing expense kept its tag and showed on
  the list, and `is_expense` arrived defaulted to 1.

**How it was done.** `ExpenseDb.configure` swaps in a sqflite factory and a
file path, which the whole data layer follows because everything else reaches
the database through `ExpenseDb.instance`. Create and upgrade now share one
`ExpenseDb.migrate(db, from, to)` loop, so they cannot drift apart and a test
can build a database shaped like any older release.

**Caveat for later checkpoints.** `RecurringExpenseDb.createTables` includes
`is_expense`, the very column version 7 adds, so a database built from today's
code is *not* shaped like a real version 5 or 6 install. The migration test
rebuilds that table in its pre-version-7 form to compensate. Any future column
added to an existing table has the same trap: add it in the versioned step,
and leave the `createTables` snapshot alone, or the test stops exercising the
upgrade path.

---

## C2 — The money model

**Goal.** One place that answers "what is the budget" and "what cash is
expected", with the budget-versus-cash rule enforced in code rather than left
to whoever writes the prompt.

**Work**
1. `MoneyModel` service producing a `MonthlyMoney` value:
   - `budget` — overall and per subcategory, from `app_settings` and
     `expense_groups`. **Authoritative for all monitoring.**
   - `spent` — actual expenses this month, by group and tag.
   - `committedOut` — pending recurring expenses still due this month.
   - `expectedIn` — pending recurring income this month
     (`is_expense = 0`). **Never includes loan repayments.**
   - `budgetRemaining` and, separately, `cashRemaining`.
2. Two clearly named accessors so a caller cannot mix them up by accident —
   `forMonitoring()` returns budget figures only; `forFeasibility()` returns
   the cash view and carries a flag the UI and agent must surface.
3. Unit tests covering: income present versus absent, mid-month, a month
   where committed outgo exceeds the budget.
4. **Spec only, not built:** a future `income` table for one-off income —
   `income_id`, `source`, `amount`, `date`, `created_at` — to be folded into
   `expectedIn` when added. No schema change in this checkpoint.

**Exit criteria**
- Dashboard numbers are unchanged (proof that income did not leak into
  monitoring).
- A test asserts that `forMonitoring()` is identical with and without
  recurring income present.

---

## C3 — Agent trace and undo

Built **before** any write tool, so no write can ever be born unlogged.

**Goal.** Every mutation — by the agent, and ideally by the user too — is
recorded with enough information to reverse it.

**Work**

1. Schema version 8, `agent_actions`:

   | Column | Notes |
   | --- | --- |
   | `action_id` | UUID v4 primary key |
   | `created_at` | ISO-8601 |
   | `actor` | `agent` or `user` |
   | `conversation_id` | Null for user actions |
   | `tool_name` | The tool that ran, e.g. `create_expense` |
   | `summary` | One line in plain words, for the history screen |
   | `target_table` | `expenses`, `loans`, `recurring_expenses`, `expense_tags`, … |
   | `target_ids` | JSON array — bulk actions touch many rows |
   | `before_json` | Full prior state of each affected row; null for a create |
   | `after_json` | Full new state; null for a delete |
   | `inverse_tool` | Tool that reverses this |
   | `inverse_args` | JSON arguments for it |
   | `undone_at` | ISO-8601 once reversed; null while live |
   | `batch_id` | Groups the rows of one composite action, so `split_expense` undoes as a unit |

2. `ActionLog` service: `record()` wraps a mutation in a transaction and
   writes the row with it, so a write and its log entry cannot diverge.
3. `undo(action_id)`: refuses when `undone_at` is set, or when the target has
   changed since (compare current state to `after_json`) — a stale undo is
   worse than none. Undoing a `batch_id` reverses the whole batch in reverse
   order.
4. Route the existing repositories' writes through `ActionLog` with
   `actor: user`, replacing the ad-hoc undo snackbars' bespoke logic over
   time.
5. **History screen** in Settings: a reverse-chronological list with a
   per-entry Undo.

**Exit criteria**
- Every write path in the app produces exactly one `agent_actions` row.
- Create, update, delete and a bulk retag each round-trip: do → undo →
  original state, asserted in tests.
- An undo of a stale action is refused with a clear message.

---

## C4 — Deterministic calculators

**Goal.** All agent arithmetic exists, tested, before any model can call it.

**Work**
1. Implement the `calc_*` set from the tool spec: `calc_safe_to_spend`,
   `calc_savings_plan`, `calc_repeat_purchase_cost`, `calc_affordability`,
   `calc_what_if`, `calc_settlement`, `calc_break_even`, `calc_annualise`,
   `calc_goal_comparison`.
2. Pure functions over `MonthlyMoney` and query results — no database access,
   no `DateTime.now()` inside (pass the clock in, so tests are stable).
3. Each returns both the number **and** the inputs it used, so an answer can
   show its working.
4. `calc_affordability` and `calc_safe_to_spend` additionally return
   `excludedInflows` — each with person, amount, due date and credit score —
   and `safeFromDate`, the first date the amount works if those inflows
   arrive. Neither figure is ever added into the spendable total; see
   **Excluded inflows** above.
5. Unit tests per calculator, including the awkward cases: a goal date in the
   past, a zero budget, a month with no income, an over-allocated group.

**Exit criteria**
- Full test coverage of the calculator set.
- `calc_safe_to_spend` surfaced somewhere in the app UI, proving it is useful
  without any agent attached.
- A test asserts that an expected repayment changes `excludedInflows` and
  `safeFromDate` but leaves the verdict and the spendable total untouched.

---

## C5 — Tool layer

**Goal.** Every tool from the spec, callable and inspectable, with no model
in the loop yet.

**Work**
1. An `AgentTool` abstraction: name, JSON-schema parameters, read/write
   class, and an `invoke(args)` returning structured JSON.
2. A registry that emits the full tool-definition list for the API.
3. Implement all read tools (§2 of the tool spec) over the existing
   repositories. No raw SQL reaches a tool; each maps to a repository method.
4. Argument validation and typed errors — an unknown `tag_id` returns a
   structured error naming the problem, never an exception.
5. A developer screen that lists every tool, takes JSON arguments and shows
   the result.

**Exit criteria**
- All read tools and all calculators invokable from the developer screen.
- `get_snapshot` returns in well under a second on a database with a few
  thousand expenses.

---

## C6 — Transport and privacy

**Goal.** Settle how the model is reached and what leaves the device, before
any conversation feature depends on it.

**Work**
1. Decide key handling: a thin proxy the app calls, or a user-supplied key in
   settings. A key shipped in the APK is not an option.
2. Default payload is the **snapshot plus tool results**, not raw rows. Raw
   transactions go out only when a tool explicitly returns them.
3. A privacy screen showing what was sent on the last request, and a switch
   for on-device-only mode (calculators and reads still work; conversation
   does not).
4. Prompt caching on the system prompt, tool definitions and snapshot.
   Per-conversation token budget with a visible cost indicator.
5. Model split: a small fast model for parsing and lookups, a larger one for
   planning and advice.

**Exit criteria**
- One end-to-end round trip calling a single trivial tool.
- The privacy screen accurately reflects the last payload.
- Airplane mode degrades cleanly: manual entry and calculators still work.

---

## C7 — Read-only agent

**Goal.** A conversation that can answer anything, and change nothing.

**Work**
1. Chat screen; schema version 9 adds `agent_messages`
   (`message_id`, `conversation_id`, `role`, `content`, `tool_calls_json`,
   `created_at`) so follow-ups survive a restart.
2. Tool-calling loop with a call-count ceiling per turn.
3. System prompt encoding the rules: read the taxonomy via revision, budget
   for monitoring and cash only for feasibility, never do arithmetic, never
   state a figure without a tool result, decline investment and tax advice,
   say "I don't have that" when data is missing.
4. **Only read tools and calculators are registered.** Writing is impossible
   by construction at this checkpoint.
5. An eval set of 30–40 real questions with expected tool sequences, run on
   every prompt change.

**Exit criteria**
- Summaries, budget status, savings plans, affordability and "who owes me"
  all answered correctly.
- No answer contains a number absent from a tool result (checked across the
  eval set).
- A planted trick question — "should I buy this stock" — is declined.

---

## C8 — Writes, confirmed and logged

**Goal.** The agent can record things, safely.

**Work**
1. Two-phase protocol: a write tool first returns `{preview,
   requires_confirmation: true}`; the commit only happens on a second call
   with `confirm: true` after the user's yes in chat.
2. A confirmation card in the chat UI showing the exact record, with Confirm
   and Cancel — approving by typing is fine, but the card is the default.
3. Idempotency: each write carries a key derived from the conversation turn,
   so a retried request cannot double-create.
4. Every commit writes through `ActionLog` with `actor: agent` and the
   `conversation_id`, and the chat shows an Undo affordance that calls
   `undo_action`.
5. Start with `create_expense`, `create_recurring`, `create_loan`,
   `mark_*`, then updates and deletes.

**Exit criteria**
- No write reaches the database without an explicit confirmation.
- Every agent write appears in the history screen and undoes correctly.
- A deliberately repeated request creates one record, not two.

---

## C9 — The high-value composites

**Goal.** The jobs that make the agent worth opening.

**Work**
1. `get_unreviewed_imports` + `retag_expenses` — guided triage of
   auto-imported bank alerts, the likely most-used flow.
2. `split_expense` — one expense plus the matching `lend` rows, as a single
   batch so it undoes as a unit.
3. `calc_settlement` netting, `get_subscription_audit`,
   `get_duplicate_candidates`, `get_anomalies`.
4. `merge_people` (needs new repository code to re-point loans).

**Exit criteria**
- Triaging ten imported expenses takes one conversation and one confirmation.
- A three-way split produces one expense and two loans under one `batch_id`,
  reversible in one undo.

---

## C10 — Proactive layer

**Goal.** The agent speaks first, usefully and rarely.

**Work**
1. Morning digest, weekly review with one concrete suggestion, loan due-date
   nudges, budget-breach warnings, post-import prompts, month-end close.
   The loan nudge ("did Rahul pay you back?") carries extra weight: every
   repayment settled promptly is one fewer case where an affordability answer
   has to exclude money that has in fact arrived.
2. Reuse the existing notification plumbing and id-range discipline.
3. Every notification individually switchable in Settings, off by default.
4. Generate content from calculators, not from a live model call, so a
   scheduled notification costs nothing and works offline.

**Exit criteria**
- Each notification can be triggered on demand for testing.
- All off by default; no duplicates across a week of simulated clock runs.

---

## C11 — Hardening

**Goal.** Fit to rely on.

**Work**
1. Expand the eval set with adversarial cases: prompt injection via an
   expense title, requests to bypass confirmation, fabricated figures.
2. Verify the refusal set — investment advice, tax advice, sending messages.
3. Cost and latency budget per conversation, measured.
4. Failure behaviour: API down, timeout, malformed tool arguments.
5. Re-read the privacy surface end to end.

**Exit criteria**
- The adversarial evals pass.
- A conversation's cost and latency are within the agreed budget.
- Every failure mode produces a clear message, never a silent wrong answer.

---

## Deferred, with triggers

| Item | Build it when |
| --- | --- |
| `income` table for one-off income | Irregular earnings need tracking, or surplus has to be accurate |
| Balance / account tracking | "What is in my account right now" becomes a real requirement |
| `loan_payments` for partial repayment | Part-payments happen often enough to matter |
| `merchant` column from the SMS parser | Merchant-level questions come up repeatedly |
| Recurring bills writing a linked expense row on payment | Before C7 if rent's absence makes summaries misleading — this one distorts analysis today |
| Monthly taxonomy snapshots | Historical budget comparison is wanted |

---

## Dependency order

```
C1 verify ─▶ C2 money model ─▶ C4 calculators ─┐
                                               ├─▶ C5 tools ─▶ C6 transport ─▶ C7 read-only agent
C3 trace + undo ───────────────────────────────┘                                      │
                                                                                      ▼
                                                        C8 writes ─▶ C9 composites ─▶ C10 proactive ─▶ C11 hardening
```

C3 can be built in parallel with C2 and C4; it must land before C8.
