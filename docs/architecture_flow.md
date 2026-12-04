# Expense Tracker Architecture Flow

```mermaid
flowchart TD
    U[User] --> FL[Flutter UI Layer]

    subgraph UI[Flutter Presentation]
      APP[main.dart + app.dart]
      EXP[Expenses Screen]
      HOME[HomePage / Analytics]
      NEW[NewExpense Bottom Sheet]
      CHART[Charts + Month Tiles]
      APP --> EXP
      EXP --> NEW
      EXP --> HOME
      HOME --> CHART
    end

    FL --> UI

    subgraph DOMAIN[Domain/Data Access]
      REPO[ExpenseRepository]
      MODEL[Expense Model]
    end

    UI --> REPO
    REPO --> MODEL

    subgraph DB[Local Persistence]
      SQLITE[(sqflite DB: expense_tracker.db)]
      T1[expenses table]
      T2[category_targets table]
      SQLITE --> T1
      SQLITE --> T2
    end

    REPO --> SQLITE

    subgraph REM[Reminder Pipeline]
      NRS[NoExpenseReminderService]
      FLN[flutter_local_notifications]
      NRS --> FLN
      REPO --> NRS
    end

    subgraph PLATFORM[Android Platform Channel]
      SPC[SmsPermissionService]
      NAC[NotificationAccessService]
      MC[MethodChannel expense_tracker/sms_permissions]
      MA[MainActivity.kt]
      SPC --> MC
      NAC --> MC
      MC --> MA
    end

    EXP --> SPC
    EXP --> NAC

    subgraph INGEST[Android Auto Import]
      SMS[SmsReceiver]
      NLS[BankAlertNotificationListenerService]
      PARSER[SmsParser]
      STORE[SmsExpenseStore]
      SMS --> PARSER
      NLS --> PARSER
      PARSER --> STORE
      STORE --> SQLITE
    end

    EXTERNAL1[Incoming Bank SMS] --> SMS
    EXTERNAL2[Bank Alert Notifications] --> NLS

    SQLITE -. read refreshed data .-> REPO
    REPO -. rebuild UI state .-> UI
```

## Runtime Flow (high level)

1. `main.dart` creates `ExpenseRepository`, initializes reminder service, then launches app.
2. `Expenses` and `HomePage` load data through `ExpenseRepository`.
3. Repository reads/writes `sqflite` tables (`expenses`, `category_targets`).
4. Android side can auto-insert expenses from SMS/notifications into the same SQLite DB.
5. Flutter screens reload from repository on resume/user actions, showing newly imported records.
6. Reminder service checks today's data and schedules a 9 PM reminder when needed.
