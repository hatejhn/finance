# Architecture - Finance Tracker

The Finance Tracker is a Blazor Web App on .NET 10 that stores everything in Microsoft SQL Server 2022. All business rules, checks and balance math run inside SQL Server, through constraints, views and stored procedures. The app reaches the database only through repositories that use Dapper and Microsoft.Data.SqlClient. Docker Compose runs the whole system.

![Finance Tracker architecture](Architecture.svg)

## 1. The parts

| Part | What it is | Where |
|---|---|---|
| Browser | Shows the pages. After the first load, clicks and UI updates travel over a SignalR connection (WebSocket). | |
| Blazor Web App | ASP.NET Core on .NET 10. Pages use the Interactive Server render mode (set once in `App.razor`). Login and Register are marked `[ExcludeFromInteractiveRouting]` and render statically, because they set the auth cookie. | `src/FinanceTracker/` |
| Cookie authentication | Cookie `FinanceTracker.Auth`: HttpOnly, SameSite=Lax, 8 hours with sliding expiry. Login path `/login`, sign out with `POST /logout`. Every signed-in user is an Admin. | `Program.cs` |
| Data protection keys | The keys that encrypt the cookie are saved to `DataProtection:KeysPath` (the `dp-keys` volume at `/keys`), so restarting the web container does not sign everyone out. | `Program.cs`, `docker-compose.yml` |
| Services | `CurrentAdmin` (reads the AdminId claim), `ToastService` (messages after a save), `PasswordHasher` (PBKDF2-SHA256). | `Services/` |
| Repositories | One class per area. Reads use `SELECT ... FROM dbo.vw_... WHERE AdminId = @AdminId`; writes use `EXEC dbo.sp_...` with `CommandType.StoredProcedure`. All values are parameters. | `Data/Repositories.cs`, `Data/IRepositories.cs` |
| Error mapping | `SqlErrors.RunAsync` turns SQL Server errors into `BusinessRuleException`: 50000-50999 keep the procedure's message; 2627/2601 become "That record already exists."; 547 becomes a data-rule message; anything else is logged and replaced with a generic message. | `Data/BusinessRuleException.cs` |
| Microsoft SQL Server 2022 | Database `FinanceTrackerDb`: 6 tables, 39 constraints, 7 extra indexes, 5 views, 12 stored procedures. | `database/*.sql` |

## 2. Docker Compose services

| Service | Image / build | What it does | Ports and volumes |
|---|---|---|---|
| db | `mcr.microsoft.com/mssql/server:2022-latest` (Developer edition, `linux/amd64`) | Runs Microsoft SQL Server 2022. A healthcheck runs `sqlcmd ... SELECT 1` every 10 s. | `${DB_PORT:-1433}:1433`; volume `mssql-data` at `/var/opt/mssql` |
| db-init | Same SQL Server image, used for its `sqlcmd` tool | Waits until db is healthy, runs `scripts/db-init.sh`, which runs `database/01_create_database.sql` to `05_seed.sql` with sqlcmd, then exits. The scripts are safe to run again (`IF ... IS NULL`, `CREATE OR ALTER`, seed only when `Admins` is empty). | Mounts `./database` and `./scripts` read-only |
| web | Built from `Dockerfile` (.NET 10 SDK build stage, ASP.NET Core runtime stage) | Runs the Blazor app. Starts only after db-init has finished successfully. Connection string `ConnectionStrings__FinanceTrackerDb` points at `Server=db,1433`. | `${APP_PORT:-8080}:8080`; volume `dp-keys` at `/keys` |

The SA password comes from `.env` (`MSSQL_SA_PASSWORD`, copied from `.env.example`). It is never in the code.

## 3. Request flow: record an expense

The admin opens the Record sheet (TransactionSheet) on the Dashboard or the Transactions page, picks an account and an expense category, types an amount and saves.

```mermaid
sequenceDiagram
    autonumber
    actor Admin
    participant Sheet as TransactionSheet.razor
    participant Repo as TransactionRepository
    participant SP as sp_RecordTransaction
    participant DB as Accounts / Categories / Transactions

    Admin->>Sheet: Fill in account, category, amount, date, note. Click Save
    Sheet->>Repo: RecordAsync(adminId, NewTransaction)
    Repo->>SP: EXEC dbo.sp_RecordTransaction @AdminId, @AccountId, @CategoryId, @TransactionType = 'EXPENSE', @Amount, @TransactionDate, @Notes
    SP->>SP: SET XACT_ABORT ON. Check amount > 0 (50005) and type (50012)
    SP->>DB: BEGIN TRANSACTION
    SP->>DB: SELECT Balance FROM Accounts WITH (UPDLOCK, HOLDLOCK) WHERE Id, AdminId, IsActive = 1
    alt account missing, not this Admin's, or archived
        SP-->>Repo: THROW 50001
    end
    SP->>DB: SELECT CategoryType FROM Categories
    alt category missing or not EXPENSE
        SP-->>Repo: THROW 50002 or 50003
    end
    alt Amount > Balance
        SP->>DB: ROLLBACK (in CATCH)
        SP-->>Repo: THROW 50004 "Not enough money in this account. Available balance is N."
        Repo-->>Sheet: BusinessRuleException(message, 50004)
        Sheet-->>Admin: Message in the form (alert alert--error). Nothing saved
    else enough money
        SP->>DB: INSERT INTO Transactions
        SP->>DB: UPDATE Accounts SET Balance = Balance - @Amount
        SP->>DB: COMMIT TRANSACTION
        SP-->>Repo: TransactionId, NewBalance
        Repo-->>Sheet: RecordTransactionResult
        Sheet-->>Admin: Toast "Expense saved" with the new balance, then OnSaved reloads the page
    end
```

Why this is safe:

- The `UPDLOCK, HOLDLOCK` lock makes a second save on the same account wait until the first one commits. Two expenses cannot both pass the balance check.
- With `SET XACT_ABORT ON` and the `CATCH` block, any error rolls back the INSERT and the UPDATE together.
- `CK_Accounts_Balance (Balance >= 0)` would still refuse a negative balance if a procedure had a bug.

## 4. Page to database map

| Page (route) | Repository methods | Views read | Procedures called |
|---|---|---|---|
| Login (`/login`) | AuthRepository.GetForLoginAsync | | sp_GetAdminForLogin |
| Register (`/register`) | AuthRepository.RegisterAsync | | sp_RegisterAdmin |
| Dashboard (`/`) | DashboardRepository.GetSummaryAsync, BudgetRepository.GetForMonthAsync, AccountRepository.GetActiveAsync, TransactionRepository.GetAsync; TransactionSheet and TransferSheet | vw_AccountSummary, vw_MonthlyBudgetStatus, vw_TransactionDetails (sp_GetDashboardSummary also reads vw_AccountSummary and vw_MonthlyBudgetStatus) | sp_GetDashboardSummary, sp_RecordTransaction, sp_TransferFunds |
| Transactions (`/transactions`) | TransactionRepository.GetAsync, AccountRepository.GetActiveAsync, CategoryRepository.GetAllAsync; TransactionSheet | vw_TransactionDetails, vw_AccountSummary, vw_CategoryList | sp_RecordTransaction |
| CSV export (`/export/transactions.csv`) | TransactionRepository.GetAsync | vw_TransactionDetails | |
| Transfers (`/transfers`) | TransferRepository.GetAsync; TransferSheet | vw_TransferHistory, vw_AccountSummary (sheet) | sp_TransferFunds |
| Accounts (`/accounts`) | AccountRepository.GetActiveAsync, AddAsync, UpdateAsync, ArchiveAsync | vw_AccountSummary | sp_AddAccount, sp_UpdateAccount, sp_ArchiveAccount |
| Budgets (`/budgets`) | BudgetRepository.GetForMonthAsync, SetAsync, DeleteAsync; CategoryRepository.GetAllAsync | vw_MonthlyBudgetStatus, vw_CategoryList | sp_SetMonthlyBudget, sp_DeleteBudget |
| Categories (`/categories`) | CategoryRepository.GetAllAsync, AddAsync, UpdateAsync | vw_CategoryList | sp_AddCategory, sp_UpdateCategory |

Every procedure is explained in [SP_EXPLANATION.md](SP_EXPLANATION.md).

## 5. Folder structure

```text
finance-tracker/
├── README.md                     How to run, demo login
├── docker-compose.yml            Services db, db-init, web; volumes mssql-data, dp-keys
├── Dockerfile                    Builds the web image (.NET 10)
├── .env.example                  MSSQL_SA_PASSWORD, APP_PORT, DB_PORT
├── Makefile                      make up, down, logs, reset, sql, test-db, backup
├── FinanceTracker.slnx
├── database/                     Run in order by db-init
│   ├── 01_create_database.sql    FinanceTrackerDb
│   ├── 02_tables.sql             6 tables, constraints, indexes
│   ├── 03_views.sql              5 views (read side)
│   ├── 04_procedures.sql         12 stored procedures (write side and logic)
│   ├── 05_seed.sql               Sample data through the procedures
│   └── tests.sql                 Database tests (make test-db)
├── scripts/
│   ├── db-init.sh                Waits for SQL Server, runs database/*.sql with sqlcmd
│   └── reset-db.sh               Deletes the database volume and starts again
├── docs/
│   ├── ARCHITECTURE.md           This file
│   ├── Architecture.svg          System diagram
│   ├── LMR.md                    Logical model, normalization
│   ├── ERD.md, ERD.svg           Entity-relationship diagram
│   ├── DDR.md                    Data dictionary
│   ├── SP_EXPLANATION.md         Every view and procedure
│   ├── USER_STORIES.md           Stories traced to the database
│   └── UI_GUIDE.md               Design rules
└── src/FinanceTracker/
    ├── Program.cs                Services, cookie auth, data protection, endpoints
    ├── Fmt.cs                    Money and date formatting (₱)
    ├── appsettings.json          Connection string FinanceTrackerDb (local)
    ├── Data/
    │   ├── Models.cs             Records for view rows and procedure inputs
    │   ├── IRepositories.cs      Repository interfaces
    │   ├── Repositories.cs       Dapper calls to views and procedures
    │   └── BusinessRuleException.cs  SQL error to user message
    ├── Endpoints/
    │   └── ExportEndpoints.cs    GET /export/transactions.csv
    ├── Services/                 CurrentAdmin, PasswordHasher, ToastService
    ├── Components/
    │   ├── App.razor, Routes.razor, _Imports.razor
    │   ├── Layout/               MainLayout, AuthLayout, ReconnectModal, RedirectToLogin
    │   ├── Pages/                Dashboard, Transactions, Transfers, Accounts, Budgets,
    │   │                         Categories, Login, Register, Error, NotFound
    │   ├── Dashboard/            StatCards, BudgetAlerts, RecentActivity, AccountList,
    │   │                         SpendingByCategory, DashboardSkeleton
    │   ├── Transactions/         TransactionSheet
    │   ├── Transfers/            TransferSheet
    │   └── UI/                   PageHeader, Sheet, ConfirmDialog, EmptyState, MonthPicker,
    │                             StatusBadge, Icon, ToastHost
    └── wwwroot/                  app.css, favicon.svg
```

## 6. Security notes

- No SQL text is built from user input. Optional filters in `TransactionRepository.GetAsync` add fixed SQL fragments and pass every value as a parameter; `LIKE` wildcards in search text are escaped.
- Every query and procedure is scoped by `AdminId`, which comes from the sign-in cookie (`CurrentAdmin`), never from the page.
- Passwords are hashed with PBKDF2-SHA256 in the app. SQL Server only stores and returns the hash.
- The CSV export prefixes cells that start with `=`, `+`, `-` or `@` so spreadsheets do not run them as formulas.
- The app connects as `sa` in the Compose setup. A restricted login that can only run the procedures and read the views would be a further step; it is not in the scripts today.
