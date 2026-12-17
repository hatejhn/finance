# Finance Tracker

Personal finance tracker built with Blazor (.NET 10) and Microsoft SQL Server 2022. Admins sign in, keep their money in accounts (cash, bank, e-wallet, savings), record income and expenses, move money between accounts and set a monthly spending limit per category. Made for the DBA System Evaluation: the rules live in the database as constraints, views and stored procedures, and the app only calls them.

## Features

- Admin sign-up and sign-in with a password (PBKDF2-SHA256 hash, cookie login).
- Accounts: add, edit and archive. Types are Cash, Bank, E-Wallet and Savings. An account balance can never go below zero.
- Categories: a shared list of income and expense categories. Add and edit.
- Income and expense entries. Each entry updates the account balance in the same database transaction.
- Transfers between two of your own accounts.
- Monthly budgets per expense category, with a status (on track, near limit, over limit) on the dashboard.
- Dashboard with total balance, the month's income and expenses, and budget alerts.
- Transaction history with CSV export.
- Money shown in Philippine pesos (₱).

## Database (Microsoft SQL Server)

- 6 tables in 3NF: `Admins`, `Accounts`, `Categories`, `Transactions`, `Transfers`, `Budgets`.
- All 5 constraint types: PRIMARY KEY, FOREIGN KEY, UNIQUE, DEFAULT and CHECK. Names follow `PK_`, `FK_`, `UQ_`, `DF_`, `CK_`. No foreign key uses `ON DELETE CASCADE`; accounts are archived (`IsActive = 0`) so history is never lost.
- 7 indexes on the foreign keys and the date columns used by reports.
- 5 views: `vw_AccountSummary`, `vw_TransactionDetails`, `vw_TransferHistory`, `vw_MonthlyBudgetStatus`, `vw_CategoryList`.
- 12 stored procedures: `sp_RegisterAdmin`, `sp_GetAdminForLogin`, `sp_AddAccount`, `sp_UpdateAccount`, `sp_ArchiveAccount`, `sp_AddCategory`, `sp_UpdateCategory`, `sp_RecordTransaction`, `sp_TransferFunds`, `sp_SetMonthlyBudget`, `sp_DeleteBudget`, `sp_GetDashboardSummary`.
- Sample data that is loaded through the stored procedures, so it follows the same rules as the app.

### How the app talks to the database

There is no SQL text in the pages. Pages call repositories in `src/FinanceTracker/Data/Repositories.cs`, which use Dapper and `Microsoft.Data.SqlClient` to read the views and run the stored procedures. When SQL Server rejects a change (for example, an expense larger than the account balance), the procedure raises an error with a plain message. The repository turns it into a `BusinessRuleException` and the page shows that message.

## Screenshots

Captured at 1440 px wide with data that matches `database/05_seed.sql`.

### Sign in
![Sign in](docs/screenshots/01-login.png)
Admin login with the demo account shown under the form.

### Dashboard
![Dashboard](docs/screenshots/02-dashboard.png)
Total balance, income, expenses and net savings for the chosen month (`sp_GetDashboardSummary`), budget alerts (`vw_MonthlyBudgetStatus`), recent activity, spending by category and accounts.

### Transactions
![Transactions](docs/screenshots/03-transactions.png)
Income and expense history from `vw_TransactionDetails`, with date, type, account, category and text filters, totals for the filtered rows, and CSV export.

### Record entry
| | |
|---|---|
| ![Record entry](docs/screenshots/09-record-entry-sheet.png) | ![Expense blocked](docs/screenshots/10-record-entry-error.png) |
| The income or expense form (`sp_RecordTransaction`). | An expense larger than the balance is blocked by SQL Server (error 50004) and the message shows in the form. |

### Transfers
| | |
|---|---|
| ![Transfers](docs/screenshots/04-transfers.png) | ![New transfer](docs/screenshots/11-transfer-sheet.png) |
| Transfer history from `vw_TransferHistory`. | New transfer (`sp_TransferFunds`) with before and after balances for both accounts. |

### Accounts
| | |
|---|---|
| ![Accounts](docs/screenshots/05-accounts.png) | ![Archive blocked](docs/screenshots/12-archive-dialog.png) |
| Active accounts with live balances from `vw_AccountSummary`. | An account that still holds money cannot be archived (`sp_ArchiveAccount`, error 50013). |

### Budgets
![Budgets](docs/screenshots/06-budgets.png)
Monthly limits per expense category: On Track, Near Limit (80% used) and Over Limit (100% used).

### Categories
![Categories](docs/screenshots/07-categories.png)
Income and expense categories from `vw_CategoryList`, with how many entries use each one.

### Phone (390 px wide)
| Dashboard | Transactions | Budgets |
|---|---|---|
| <img src="docs/screenshots/m-dashboard.png" width="240" alt="Dashboard on a phone"> | <img src="docs/screenshots/m-transactions.png" width="240" alt="Transactions on a phone"> | <img src="docs/screenshots/m-budgets.png" width="240" alt="Budgets on a phone"> |

## Quick start on macOS

Works on Apple Silicon and Intel Macs.

1. Install [Docker Desktop for Mac](https://www.docker.com/products/docker-desktop/).
2. Apple Silicon only: open Docker Desktop > Settings > General and turn on **Use Rosetta for x86_64/amd64 emulation on Apple Silicon**. SQL Server has no arm64 image, so it runs as amd64 through Rosetta. The web app image runs natively on arm64.
3. Give Docker at least 4 GB of memory (Settings > Resources). SQL Server needs 2 GB on its own.
4. From the project folder:

   ```bash
   cp .env.example .env
   docker compose up -d --build
   ```

5. Open http://localhost:8080 and sign in with the demo account:

   | Email | Password |
   |---|---|
   | admin@financetracker.local | Admin@123 |

The first start takes 1 to 2 minutes. SQL Server has to start, then the `db-init` container runs the scripts in `database/`, and only then does the web app start. Follow it with `docker compose logs -f db-init`.

What starts:

| Service | What it does |
|---|---|
| `db` | Microsoft SQL Server 2022 Developer edition. Data is kept in the `mssql-data` volume. |
| `db-init` | Runs `database/01..05` with sqlcmd, then exits. The scripts are safe to run again, so it runs on every `up`. The sample data is added only when `Admins` is empty. |
| `web` | The Blazor app on port 8080. Sign-in keys are kept in the `dp-keys` volume, so a restart does not sign you out. |

### Make targets

| Command | What it does |
|---|---|
| `make up` | Build and start everything |
| `make down` | Stop the containers. Data is kept. |
| `make logs` | Follow the logs |
| `make reset` | Delete the database volume and start again. Asks first. |
| `make sql` | Open a sqlcmd shell inside the `db` container |
| `make test-db` | Run `database/tests.sql` |
| `make demo` | Run `database/sp_demo.sql`, a walkthrough of every view and procedure for the defense. Changes nothing. |
| `make security APP_DB_PASSWORD=...` | Create the least-privilege login `financetracker_app` (`database/security.sql`) |
| `make backup` | Run `database/backup.sql` and copy the backup files to `./backups` |

## Connect to the database from your Mac

Use Azure Data Studio, the VS Code mssql extension, DBeaver or any SQL Server client:

| Setting | Value |
|---|---|
| Server | `localhost,1433` (or your `DB_PORT`) |
| Authentication | SQL login |
| User | `sa` |
| Password | `MSSQL_SA_PASSWORD` from `.env` |
| Database | `FinanceTrackerDb` |
| Encrypt / Trust server certificate | Turn on "Trust server certificate" |

## Run the app without Docker

You can run only the app with the .NET 10 SDK and keep SQL Server in Docker. This is the quickest loop while you change the UI.

```bash
docker compose up -d db db-init
dotnet run --project src/FinanceTracker
```

The connection string in `src/FinanceTracker/appsettings.json` points to `localhost,1433` with user `sa` and the same default password as `.env.example` (`FinTrack#Dev2026`). If you changed the password in `.env`, set it for your machine without editing the file:

```bash
dotnet user-secrets init --project src/FinanceTracker
dotnet user-secrets set "ConnectionStrings:FinanceTrackerDb" "Server=localhost,1433;Database=FinanceTrackerDb;User Id=sa;Password=<your password>;TrustServerCertificate=True;Encrypt=True" --project src/FinanceTracker
```

`dotnet run` prints the local address (http://localhost:5137 by default).

## Project structure

```
finance-tracker/
├── database/                 SQL Server scripts, run in order by db-init
├── docs/                     Design and database documents
├── scripts/
│   ├── db-init.sh            Waits for SQL Server, then runs database/01..05
│   └── reset-db.sh           Deletes the data volume and rebuilds
├── src/FinanceTracker/
│   ├── Components/
│   │   ├── Layout/           Main and sign-in layouts
│   │   ├── Pages/            One file per screen
│   │   ├── UI/               Shared parts: PageHeader, Sheet, ConfirmDialog, EmptyState, ...
│   │   ├── Dashboard/        Stat cards and budget alerts
│   │   ├── Transactions/     Record income or expense sheet
│   │   └── Transfers/        Transfer sheet
│   ├── Data/                 Models and repositories (the only code that reaches the database)
│   ├── Endpoints/            CSV export
│   ├── Services/             Current admin, password hashing, toasts
│   ├── wwwroot/              app.css and static files
│   └── Program.cs
├── .env.example
├── docker-compose.yml
├── Dockerfile
├── FinanceTracker.slnx
└── Makefile
```

## Documents

| Document | What it covers |
|---|---|
| [docs/LMR.md](docs/LMR.md) | Logical model: relational schema, normalization, relationships |
| [docs/DDR.md](docs/DDR.md) | Data dictionary: every column, constraint, index, view and procedure |
| [docs/ERD.md](docs/ERD.md) | Entity-relationship diagram |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | How the browser, Blazor app, repositories and SQL Server fit together |
| [docs/SP_EXPLANATION.md](docs/SP_EXPLANATION.md) | Every stored procedure: parameters, steps, errors |
| [docs/USER_STORIES.md](docs/USER_STORIES.md) | Each user story traced to its screen, repository method and procedure |
| [docs/UI_GUIDE.md](docs/UI_GUIDE.md) | Design rules for every screen |

## Database scripts

| File | What it does |
|---|---|
| `database/01_create_database.sql` | Creates `FinanceTrackerDb` if it does not exist |
| `database/02_tables.sql` | 6 tables, all constraints and the indexes |
| `database/03_views.sql` | 5 views |
| `database/04_procedures.sql` | 12 stored procedures |
| `database/05_seed.sql` | Sample data and the demo admin. Runs only when `Admins` is empty. |
| `database/tests.sql` | Database tests (`make test-db`) |
| `database/security.sql` | Restricted login for the app |
| `database/backup.sql` | Full backup and verify (`make backup`) |
| `database/sp_demo.sql` | Runs each stored procedure once as a demo (`make demo`) |

Scripts 01 to 05 run automatically. Run any script by hand from your Mac with sqlcmd, or inside the container with `make sql`.

## Troubleshooting

- **Port 1433 is already in use.** Another SQL Server is running on your Mac. Set `DB_PORT=1434` in `.env` and connect to `localhost,1434`. For port 8080, change `APP_PORT`.
- **The db container stops right after it starts.** The SA password is too weak. It needs 8 or more characters and 3 of: uppercase, lowercase, digit, symbol. Fix `MSSQL_SA_PASSWORD` in `.env`, then run `make reset`, because the first password is stored in the data volume. Check with `docker compose logs db`.
- **Apple Silicon: SQL Server crashes with a "qemu" error or is very slow.** Rosetta emulation is off. Turn on "Use Rosetta for x86_64/amd64 emulation on Apple Silicon" in Docker Desktop > Settings > General, restart Docker Desktop, then run `docker compose up -d`.
- **The web app does not start.** It waits for `db-init` to finish. Run `docker compose logs db-init` to see which script failed and why.
- **Start over with a clean database.** Run `make reset` (or `scripts/reset-db.sh`). This deletes all data and loads the sample data again.

## Design credits

The UI direction comes from a [Taste Labs](https://tastelabs.com/search) search of fintech references, using the TasteLabs extraction of ramp.com: light surfaces, charcoal text and one lime call to action per screen. The colors and rules taken from it, and how they were adapted, are in [docs/UI_GUIDE.md](docs/UI_GUIDE.md).
