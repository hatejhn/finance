# Data Dictionary Report (DDR) - Finance Tracker

This report lists every object in database `FinanceTrackerDb` on Microsoft SQL Server 2022: every column with its data type, size, nullability, default and constraint rule, then every constraint, index, view and stored procedure. Everything here is copied from the scripts in `database/`:

| Script | Creates |
|---|---|
| `01_create_database.sql` | Database `FinanceTrackerDb` (only if it does not exist) |
| `02_tables.sql` | 6 tables, their constraints, 7 nonclustered indexes |
| `03_views.sql` | 5 views (read side) |
| `04_procedures.sql` | 12 stored procedures (write side and logic) |
| `05_seed.sql` | Sample data, built by calling the procedures (runs only when `Admins` is empty) |

The logical model and the reasons behind it are in [LMR.md](LMR.md). Each procedure is explained step by step in [SP_EXPLANATION.md](SP_EXPLANATION.md).

## 1. Objects at a glance

| Object type | Count | Names |
|---|---|---|
| Tables | 6 | Admins, Accounts, Categories, Transactions, Transfers, Budgets |
| Columns | 40 | Admins 5, Accounts 7, Categories 4, Transactions 9, Transfers 8, Budgets 7 |
| Views | 5 | vw_AccountSummary, vw_TransactionDetails, vw_TransferHistory, vw_MonthlyBudgetStatus, vw_CategoryList |
| Stored procedures | 12 | 10 write: sp_RegisterAdmin, sp_AddAccount, sp_UpdateAccount, sp_ArchiveAccount, sp_AddCategory, sp_UpdateCategory, sp_RecordTransaction, sp_TransferFunds, sp_SetMonthlyBudget, sp_DeleteBudget. 2 read: sp_GetAdminForLogin, sp_GetDashboardSummary |
| PRIMARY KEY constraints | 6 | one per table, all on `Id` (clustered) |
| FOREIGN KEY constraints | 9 | Accounts 1, Transactions 3, Transfers 3, Budgets 2 |
| UNIQUE constraints | 4 | UQ_Admins_Email, UQ_Accounts_AdminId_Name, UQ_Categories_Name_CategoryType, UQ_Budgets_Admin_Cat_Month |
| DEFAULT constraints | 9 | Admins 1, Accounts 3, Transactions 2, Transfers 2, Budgets 1 |
| CHECK constraints | 11 | Admins 1, Accounts 2, Categories 1, Transactions 2, Transfers 2, Budgets 3 |
| All named constraints | 39 | 6 PK + 9 FK + 4 UQ + 9 DF + 11 CK |
| Nonclustered indexes (explicit) | 7 | IX_Transactions_Admin_Date, IX_Transactions_AccountId, IX_Transactions_CategoryId, IX_Transfers_Admin_Date, IX_Transfers_FromAccountId, IX_Transfers_ToAccountId, IX_Budgets_CategoryId |
| Indexes created by constraints | 10 | 6 clustered (primary keys) + 4 unique nonclustered (UNIQUE constraints) |
| Triggers, sequences, functions | 0 | none |

Conventions used in every table:

- `Id` is `INT IDENTITY(1,1)`, so SQL Server assigns it, starting at 1 and adding 1.
- Text columns are `NVARCHAR` (Unicode), so names such as "₱" or "Ñ" are stored correctly.
- Money is `DECIMAL(18,2)`: 18 digits in total, 2 after the decimal point. Largest value 9,999,999,999,999,999.99.
- `CreatedAt` is `DATETIME` with default `GETDATE()` (server local time).
- No foreign key has `ON DELETE` or `ON UPDATE CASCADE`. Every foreign key uses the default `NO ACTION`.
- Constraint names follow `PK_<Table>`, `FK_<Child>_<Parent>[_Role]`, `UQ_<Table>_<Columns>`, `DF_<Table>_<Column>`, `CK_<Table>_<Rule>`.

Abbreviations in the column tables: PK primary key, FK foreign key, UQ unique, DF default, CK check.

## 2. Tables and columns

### 2.1 Admins

Every registered user. All users have the Admin role with full access to their own data.

| Column | Data type | Size/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes, IDENTITY(1,1) | NOT NULL | identity | PK_Admins | Admin number assigned by SQL Server |
| FullName | NVARCHAR | 100 | NOT NULL | none | none | Name shown in the app. `sp_RegisterAdmin` trims spaces |
| Email | NVARCHAR | 150 | NOT NULL | none | UQ_Admins_Email, CK_Admins_Email | Sign-in email. `sp_RegisterAdmin` stores it trimmed and in lower case |
| PasswordHash | NVARCHAR | 256 | NOT NULL | none | none | PBKDF2-SHA256 hash made by the app (`PasswordHasher`). Never plain text |
| CreatedAt | DATETIME | 8 bytes | NOT NULL | GETDATE() | DF_Admins_CreatedAt | When the admin registered |

### 2.2 Accounts

A money source of one Admin: Cash, Bank, E-Wallet or Savings.

| Column | Data type | Size/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes, IDENTITY(1,1) | NOT NULL | identity | PK_Accounts | Account number |
| AdminId | INT | 4 bytes | NOT NULL | none | FK_Accounts_Admins, UQ_Accounts_AdminId_Name | Owner of the account |
| Name | NVARCHAR | 100 | NOT NULL | none | UQ_Accounts_AdminId_Name | Account name, unique per Admin (archived accounts keep their name) |
| AccountType | NVARCHAR | 20 | NOT NULL | none | CK_Accounts_AccountType | `Cash`, `Bank`, `E-Wallet` or `Savings` |
| Balance | DECIMAL | (18,2) | NOT NULL | 0 | DF_Accounts_Balance, CK_Accounts_Balance | Current balance. Stored running total, changed only by `sp_AddAccount` (opening balance), `sp_RecordTransaction` and `sp_TransferFunds` |
| IsActive | BIT | 1 bit | NOT NULL | 1 | DF_Accounts_IsActive | 1 = active, 0 = archived (soft delete by `sp_ArchiveAccount`) |
| CreatedAt | DATETIME | 8 bytes | NOT NULL | GETDATE() | DF_Accounts_CreatedAt | When the account was added |

### 2.3 Categories

Shared list of labels for income and expense entries. Categories have no owner column; every Admin sees the same list.

| Column | Data type | Size/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes, IDENTITY(1,1) | NOT NULL | identity | PK_Categories | Category number |
| Name | NVARCHAR | 50 | NOT NULL | none | UQ_Categories_Name_CategoryType | Category name, for example `Food` |
| CategoryType | NVARCHAR | 10 | NOT NULL | none | CK_Categories_CategoryType, UQ_Categories_Name_CategoryType | `INCOME` or `EXPENSE`. Cannot be changed after creation (`sp_UpdateCategory` has no type parameter) |
| Description | NVARCHAR | 200 | NULL | none | none | Optional note. The procedures store an empty string as NULL |

### 2.4 Transactions

One income or expense entry. Transfers are not stored here.

| Column | Data type | Size/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes, IDENTITY(1,1) | NOT NULL | identity | PK_Transactions | Entry number |
| AccountId | INT | 4 bytes | NOT NULL | none | FK_Transactions_Accounts | Account the money came into or went out of |
| CategoryId | INT | 4 bytes | NOT NULL | none | FK_Transactions_Categories | Category of the entry; its type must match `TransactionType` (checked by `sp_RecordTransaction`, error 50003) |
| AdminId | INT | 4 bytes | NOT NULL | none | FK_Transactions_Admins | Admin who recorded the entry |
| TransactionType | NVARCHAR | 10 | NOT NULL | none | CK_Transactions_TransactionType | `INCOME` or `EXPENSE` |
| Amount | DECIMAL | (18,2) | NOT NULL | none | CK_Transactions_Amount | Always positive. The sign comes from `TransactionType` (see `SignedAmount` in vw_TransactionDetails) |
| TransactionDate | DATE | 3 bytes | NOT NULL | CAST(GETDATE() AS DATE) | DF_Transactions_TransactionDate | Day the money moved |
| Notes | NVARCHAR | 250 | NULL | none | none | Optional note. Empty string stored as NULL |
| CreatedAt | DATETIME | 8 bytes | NOT NULL | GETDATE() | DF_Transactions_CreatedAt | When the row was saved |

### 2.5 Transfers

Money moved between two accounts of the same Admin. Not income and not spending.

| Column | Data type | Size/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes, IDENTITY(1,1) | NOT NULL | identity | PK_Transfers | Transfer number |
| FromAccountId | INT | 4 bytes | NOT NULL | none | FK_Transfers_Accounts_From, CK_Transfers_DifferentAccounts | Source account (money goes out) |
| ToAccountId | INT | 4 bytes | NOT NULL | none | FK_Transfers_Accounts_To, CK_Transfers_DifferentAccounts | Destination account (money comes in) |
| AdminId | INT | 4 bytes | NOT NULL | none | FK_Transfers_Admins | Admin who made the transfer |
| Amount | DECIMAL | (18,2) | NOT NULL | none | CK_Transfers_Amount | Amount moved, always positive |
| TransferDate | DATE | 3 bytes | NOT NULL | CAST(GETDATE() AS DATE) | DF_Transfers_TransferDate | Day of the transfer |
| Notes | NVARCHAR | 250 | NULL | none | none | Optional note. Empty string stored as NULL |
| CreatedAt | DATETIME | 8 bytes | NOT NULL | GETDATE() | DF_Transfers_CreatedAt | When the row was saved |

### 2.6 Budgets

A monthly spending limit for one expense category of one Admin.

| Column | Data type | Size/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes, IDENTITY(1,1) | NOT NULL | identity | PK_Budgets | Budget number |
| CategoryId | INT | 4 bytes | NOT NULL | none | FK_Budgets_Categories, UQ_Budgets_Admin_Cat_Month | Expense category being limited (EXPENSE only, checked by `sp_SetMonthlyBudget`, error 50007) |
| AdminId | INT | 4 bytes | NOT NULL | none | FK_Budgets_Admins, UQ_Budgets_Admin_Cat_Month | Owner of the budget |
| BudgetMonth | TINYINT | 1 byte (0 to 255) | NOT NULL | none | CK_Budgets_BudgetMonth, UQ_Budgets_Admin_Cat_Month | Month, 1 to 12 |
| BudgetYear | SMALLINT | 2 bytes (-32,768 to 32,767) | NOT NULL | none | CK_Budgets_BudgetYear, UQ_Budgets_Admin_Cat_Month | Year, 2020 or later |
| LimitAmount | DECIMAL | (18,2) | NOT NULL | none | CK_Budgets_LimitAmount | Spending limit for the month, greater than zero |
| CreatedAt | DATETIME | 8 bytes | NOT NULL | GETDATE() | DF_Budgets_CreatedAt | When the budget was first set |

## 3. Constraints per table

### 3.1 Admins

| Constraint | Type | Column(s) | Rule |
|---|---|---|---|
| PK_Admins | PRIMARY KEY | Id | Unique, not null, clustered |
| UQ_Admins_Email | UNIQUE | Email | No two admins share an email |
| CK_Admins_Email | CHECK | Email | `Email LIKE N'%_@_%._%'` (at least one character, `@`, at least one character, `.`, at least one character) |
| DF_Admins_CreatedAt | DEFAULT | CreatedAt | `GETDATE()` |

### 3.2 Accounts

| Constraint | Type | Column(s) | Rule |
|---|---|---|---|
| PK_Accounts | PRIMARY KEY | Id | Unique, not null, clustered |
| FK_Accounts_Admins | FOREIGN KEY | AdminId | References `dbo.Admins (Id)`, NO ACTION |
| UQ_Accounts_AdminId_Name | UNIQUE | AdminId, Name | One account name per Admin; two Admins may use the same name |
| CK_Accounts_Balance | CHECK | Balance | `Balance >= 0` |
| CK_Accounts_AccountType | CHECK | AccountType | `AccountType IN (N'Cash', N'Bank', N'E-Wallet', N'Savings')` |
| DF_Accounts_Balance | DEFAULT | Balance | `0` |
| DF_Accounts_IsActive | DEFAULT | IsActive | `1` |
| DF_Accounts_CreatedAt | DEFAULT | CreatedAt | `GETDATE()` |

### 3.3 Categories

| Constraint | Type | Column(s) | Rule |
|---|---|---|---|
| PK_Categories | PRIMARY KEY | Id | Unique, not null, clustered |
| UQ_Categories_Name_CategoryType | UNIQUE | Name, CategoryType | The same name may exist once as INCOME and once as EXPENSE |
| CK_Categories_CategoryType | CHECK | CategoryType | `CategoryType IN (N'INCOME', N'EXPENSE')` |

### 3.4 Transactions

| Constraint | Type | Column(s) | Rule |
|---|---|---|---|
| PK_Transactions | PRIMARY KEY | Id | Unique, not null, clustered |
| FK_Transactions_Accounts | FOREIGN KEY | AccountId | References `dbo.Accounts (Id)`, NO ACTION |
| FK_Transactions_Categories | FOREIGN KEY | CategoryId | References `dbo.Categories (Id)`, NO ACTION |
| FK_Transactions_Admins | FOREIGN KEY | AdminId | References `dbo.Admins (Id)`, NO ACTION |
| CK_Transactions_Amount | CHECK | Amount | `Amount > 0` |
| CK_Transactions_TransactionType | CHECK | TransactionType | `TransactionType IN (N'INCOME', N'EXPENSE')` |
| DF_Transactions_TransactionDate | DEFAULT | TransactionDate | `CAST(GETDATE() AS DATE)` |
| DF_Transactions_CreatedAt | DEFAULT | CreatedAt | `GETDATE()` |

### 3.5 Transfers

| Constraint | Type | Column(s) | Rule |
|---|---|---|---|
| PK_Transfers | PRIMARY KEY | Id | Unique, not null, clustered |
| FK_Transfers_Accounts_From | FOREIGN KEY | FromAccountId | References `dbo.Accounts (Id)`, NO ACTION |
| FK_Transfers_Accounts_To | FOREIGN KEY | ToAccountId | References `dbo.Accounts (Id)`, NO ACTION |
| FK_Transfers_Admins | FOREIGN KEY | AdminId | References `dbo.Admins (Id)`, NO ACTION |
| CK_Transfers_Amount | CHECK | Amount | `Amount > 0` |
| CK_Transfers_DifferentAccounts | CHECK | FromAccountId, ToAccountId | `FromAccountId <> ToAccountId` |
| DF_Transfers_TransferDate | DEFAULT | TransferDate | `CAST(GETDATE() AS DATE)` |
| DF_Transfers_CreatedAt | DEFAULT | CreatedAt | `GETDATE()` |

### 3.6 Budgets

| Constraint | Type | Column(s) | Rule |
|---|---|---|---|
| PK_Budgets | PRIMARY KEY | Id | Unique, not null, clustered |
| FK_Budgets_Categories | FOREIGN KEY | CategoryId | References `dbo.Categories (Id)`, NO ACTION |
| FK_Budgets_Admins | FOREIGN KEY | AdminId | References `dbo.Admins (Id)`, NO ACTION |
| UQ_Budgets_Admin_Cat_Month | UNIQUE | AdminId, CategoryId, BudgetMonth, BudgetYear | One limit per Admin, category and month |
| CK_Budgets_LimitAmount | CHECK | LimitAmount | `LimitAmount > 0` |
| CK_Budgets_BudgetMonth | CHECK | BudgetMonth | `BudgetMonth BETWEEN 1 AND 12` |
| CK_Budgets_BudgetYear | CHECK | BudgetYear | `BudgetYear >= 2020` |
| DF_Budgets_CreatedAt | DEFAULT | CreatedAt | `GETDATE()` |

### 3.7 Rules enforced by procedures, not by a constraint

Some rules span more than one row or table, so a CHECK constraint cannot express them. The stored procedures enforce them, and the app has no other way to write data.

| Rule | Enforced by | Error |
|---|---|---|
| An expense or transfer cannot exceed the account balance (checked before the UPDATE; CK_Accounts_Balance is the last guard) | sp_RecordTransaction, sp_TransferFunds | 50004 |
| The category type must match the transaction type | sp_RecordTransaction | 50003 |
| A budget can only be set for an EXPENSE category | sp_SetMonthlyBudget | 50007 |
| The account (and both transfer accounts) must belong to the calling Admin and be active | sp_RecordTransaction, sp_TransferFunds, sp_UpdateAccount, sp_ArchiveAccount | 50001 |
| An account with money cannot be archived | sp_ArchiveAccount | 50013 |
| A category type cannot change after creation | sp_UpdateCategory (no type parameter) | none |

## 4. Indexes

| Index | Table | Type | Key column(s) | Included columns | Source |
|---|---|---|---|---|---|
| PK_Admins | Admins | Clustered, unique | Id | | PRIMARY KEY |
| UQ_Admins_Email | Admins | Nonclustered, unique | Email | | UNIQUE |
| PK_Accounts | Accounts | Clustered, unique | Id | | PRIMARY KEY |
| UQ_Accounts_AdminId_Name | Accounts | Nonclustered, unique | AdminId, Name | | UNIQUE (also serves the FK on AdminId) |
| PK_Categories | Categories | Clustered, unique | Id | | PRIMARY KEY |
| UQ_Categories_Name_CategoryType | Categories | Nonclustered, unique | Name, CategoryType | | UNIQUE |
| PK_Transactions | Transactions | Clustered, unique | Id | | PRIMARY KEY |
| IX_Transactions_Admin_Date | Transactions | Nonclustered | AdminId, TransactionDate | TransactionType, Amount, CategoryId, AccountId | `02_tables.sql` |
| IX_Transactions_AccountId | Transactions | Nonclustered | AccountId | | `02_tables.sql` |
| IX_Transactions_CategoryId | Transactions | Nonclustered | CategoryId | | `02_tables.sql` |
| PK_Transfers | Transfers | Clustered, unique | Id | | PRIMARY KEY |
| IX_Transfers_Admin_Date | Transfers | Nonclustered | AdminId, TransferDate | | `02_tables.sql` |
| IX_Transfers_FromAccountId | Transfers | Nonclustered | FromAccountId | | `02_tables.sql` |
| IX_Transfers_ToAccountId | Transfers | Nonclustered | ToAccountId | | `02_tables.sql` |
| PK_Budgets | Budgets | Clustered, unique | Id | | PRIMARY KEY |
| UQ_Budgets_Admin_Cat_Month | Budgets | Nonclustered, unique | AdminId, CategoryId, BudgetMonth, BudgetYear | | UNIQUE (also serves the FK on AdminId) |
| IX_Budgets_CategoryId | Budgets | Nonclustered | CategoryId | | `02_tables.sql` |

SQL Server does not index foreign keys by itself. Every foreign key column is the leading column of one of the indexes above, so joins and the NO ACTION checks on delete do not scan whole tables.

## 5. Views

All views are in schema `dbo` and are created with `CREATE OR ALTER VIEW`. The app filters every view by `AdminId`, except vw_CategoryList (categories are shared).

### 5.1 vw_AccountSummary

Active accounts with activity counts. Source: `Accounts` LEFT JOIN a per-account summary of `Transactions` and a per-account summary of `Transfers` (both sides). Filter: `IsActive = 1`.

| Column | Type | Source |
|---|---|---|
| AccountId | INT | Accounts.Id |
| AdminId | INT | Accounts.AdminId |
| AccountName | NVARCHAR(100) | Accounts.Name |
| AccountType | NVARCHAR(20) | Accounts.AccountType |
| Balance | DECIMAL(18,2) | Accounts.Balance |
| CreatedAt | DATETIME | Accounts.CreatedAt |
| TransactionCount | INT | `ISNULL(COUNT(*), 0)` of Transactions for the account |
| TransferCount | INT | `ISNULL(COUNT(*), 0)` of Transfers where the account is the source or the destination (UNION ALL of both sides) |
| LastActivityDate | DATE, NULL | The later of `MAX(TransactionDate)` and `MAX(TransferDate)`; NULL when the account has no activity |

### 5.2 vw_TransactionDetails

One readable row per income or expense entry. Source: `Transactions` INNER JOIN `Accounts`, `Categories`, `Admins`. No filter, so entries on archived accounts are included (`AccountIsActive` tells them apart).

| Column | Type | Source |
|---|---|---|
| TransactionId | INT | Transactions.Id |
| AdminId | INT | Transactions.AdminId |
| AdminName | NVARCHAR(100) | Admins.FullName |
| AccountId | INT | Transactions.AccountId |
| AccountName | NVARCHAR(100) | Accounts.Name |
| AccountType | NVARCHAR(20) | Accounts.AccountType |
| AccountIsActive | BIT | Accounts.IsActive |
| CategoryId | INT | Transactions.CategoryId |
| CategoryName | NVARCHAR(50) | Categories.Name |
| TransactionType | NVARCHAR(10) | Transactions.TransactionType |
| Amount | DECIMAL(18,2) | Transactions.Amount |
| SignedAmount | DECIMAL(18,2) | `CASE WHEN TransactionType = N'INCOME' THEN Amount ELSE -Amount END` |
| TransactionDate | DATE | Transactions.TransactionDate |
| TransactionMonth | INT | `MONTH(TransactionDate)` |
| TransactionYear | INT | `YEAR(TransactionDate)` |
| Notes | NVARCHAR(250), NULL | Transactions.Notes |
| CreatedAt | DATETIME | Transactions.CreatedAt |

### 5.3 vw_TransferHistory

One row per transfer, with both account names. Source: `Transfers` INNER JOIN `Accounts` twice (alias `fa` for From, `ta` for To) and `Admins`.

| Column | Type | Source |
|---|---|---|
| TransferId | INT | Transfers.Id |
| AdminId | INT | Transfers.AdminId |
| AdminName | NVARCHAR(100) | Admins.FullName |
| FromAccountId | INT | Transfers.FromAccountId |
| FromAccountName | NVARCHAR(100) | Accounts.Name (source) |
| FromAccountType | NVARCHAR(20) | Accounts.AccountType (source) |
| ToAccountId | INT | Transfers.ToAccountId |
| ToAccountName | NVARCHAR(100) | Accounts.Name (destination) |
| ToAccountType | NVARCHAR(20) | Accounts.AccountType (destination) |
| Amount | DECIMAL(18,2) | Transfers.Amount |
| TransferDate | DATE | Transfers.TransferDate |
| Notes | NVARCHAR(250), NULL | Transfers.Notes |
| CreatedAt | DATETIME | Transfers.CreatedAt |

### 5.4 vw_MonthlyBudgetStatus

Each budget with spending for its month. Source: `Budgets` INNER JOIN `Categories`, LEFT JOIN monthly EXPENSE totals from `Transactions` grouped by AdminId, CategoryId, year and month.

| Column | Type | Source |
|---|---|---|
| BudgetId | INT | Budgets.Id |
| AdminId | INT | Budgets.AdminId |
| CategoryId | INT | Budgets.CategoryId |
| CategoryName | NVARCHAR(50) | Categories.Name |
| BudgetMonth | TINYINT | Budgets.BudgetMonth |
| BudgetYear | SMALLINT | Budgets.BudgetYear |
| LimitAmount | DECIMAL(18,2) | Budgets.LimitAmount |
| SpentAmount | DECIMAL(38,2) | `ISNULL(SUM(Amount), 0)` of EXPENSE entries for the same Admin, category, month and year |
| RemainingAmount | DECIMAL(38,2) | `LimitAmount - SpentAmount` (negative when over the limit) |
| PercentUsed | DECIMAL(9,2) | `CAST(ROUND(SpentAmount * 100.0 / LimitAmount, 2) AS DECIMAL(9,2))` |
| BudgetStatus | NVARCHAR(10) | `N'Over Limit'` when SpentAmount >= LimitAmount; `N'Near Limit'` when SpentAmount >= LimitAmount * 0.80; otherwise `N'On Track'` |
| CreatedAt | DATETIME | Budgets.CreatedAt |

### 5.5 vw_CategoryList

Categories with how many entries use them. Source: `Categories` LEFT JOIN a count of `Transactions` per CategoryId.

| Column | Type | Source |
|---|---|---|
| CategoryId | INT | Categories.Id |
| CategoryName | NVARCHAR(50) | Categories.Name |
| CategoryType | NVARCHAR(10) | Categories.CategoryType |
| Description | NVARCHAR(200), NULL | Categories.Description |
| UsageCount | INT | `ISNULL(COUNT(*), 0)` of Transactions with this category (all Admins) |

## 6. Stored procedures

All procedures are in schema `dbo`, created with `CREATE OR ALTER PROCEDURE`, and start with `SET NOCOUNT ON`. Procedures that change balances or use an explicit transaction also set `SET XACT_ABORT ON`.

| Procedure | Kind | Parameters (type, default) | Returns | Errors raised |
|---|---|---|---|---|
| sp_RegisterAdmin | Write | `@FullName NVARCHAR(100)`, `@Email NVARCHAR(150)`, `@PasswordHash NVARCHAR(256)` | `AdminId` (INT) | 50011 |
| sp_GetAdminForLogin | Read | `@Email NVARCHAR(150)` | `AdminId, FullName, Email, PasswordHash`, or no row | none |
| sp_AddAccount | Write | `@AdminId INT`, `@Name NVARCHAR(100)`, `@AccountType NVARCHAR(20)`, `@OpeningBalance DECIMAL(18,2) = 0` | `AccountId` (INT) | 50010, 50005, 50009 |
| sp_UpdateAccount | Write | `@AdminId INT`, `@AccountId INT`, `@Name NVARCHAR(100)`, `@AccountType NVARCHAR(20)` | nothing | 50001, 50010, 50009 |
| sp_ArchiveAccount | Write | `@AdminId INT`, `@AccountId INT` | nothing | 50001, 50013 |
| sp_AddCategory | Write | `@Name NVARCHAR(50)`, `@CategoryType NVARCHAR(10)`, `@Description NVARCHAR(200) = NULL` | `CategoryId` (INT) | 50012, 50009 |
| sp_UpdateCategory | Write | `@CategoryId INT`, `@Name NVARCHAR(50)`, `@Description NVARCHAR(200) = NULL` | nothing | 50002, 50009 |
| sp_RecordTransaction | Write | `@AdminId INT`, `@AccountId INT`, `@CategoryId INT`, `@TransactionType NVARCHAR(10)`, `@Amount DECIMAL(18,2)`, `@TransactionDate DATE = NULL`, `@Notes NVARCHAR(250) = NULL` | `TransactionId` (INT), `NewBalance` (DECIMAL(18,2)) | 50005, 50012, 50001, 50002, 50003, 50004 |
| sp_TransferFunds | Write | `@AdminId INT`, `@FromAccountId INT`, `@ToAccountId INT`, `@Amount DECIMAL(18,2)`, `@TransferDate DATE = NULL`, `@Notes NVARCHAR(250) = NULL` | `TransferId` (INT) | 50005, 50006, 50001, 50004 |
| sp_SetMonthlyBudget | Write | `@AdminId INT`, `@CategoryId INT`, `@BudgetMonth TINYINT`, `@BudgetYear SMALLINT`, `@LimitAmount DECIMAL(18,2)` | `BudgetId` (INT) | 50005, 50008, 50002, 50007 |
| sp_DeleteBudget | Write | `@AdminId INT`, `@BudgetId INT` | nothing | 50002 |
| sp_GetDashboardSummary | Read | `@AdminId INT`, `@Month TINYINT = NULL`, `@Year SMALLINT = NULL` | `TotalBalance, ActiveAccounts, MonthlyIncome, MonthlyExpenses, NetSavings, BudgetsNearLimit, BudgetsOverLimit, SummaryMonth, SummaryYear` | none |

### 6.1 Error numbers

| Number | Meaning | Raised by |
|---|---|---|
| 50001 | Account not found, not yours, or archived | sp_UpdateAccount, sp_ArchiveAccount, sp_RecordTransaction, sp_TransferFunds |
| 50002 | Category not found (also "Budget not found") | sp_UpdateCategory, sp_RecordTransaction, sp_SetMonthlyBudget, sp_DeleteBudget |
| 50003 | Category type does not match the transaction type | sp_RecordTransaction |
| 50004 | Not enough balance | sp_RecordTransaction, sp_TransferFunds |
| 50005 | Invalid amount | sp_AddAccount, sp_RecordTransaction, sp_TransferFunds, sp_SetMonthlyBudget |
| 50006 | Transfer to the same account | sp_TransferFunds |
| 50007 | Budget category must be an EXPENSE category | sp_SetMonthlyBudget |
| 50008 | Invalid month or year | sp_SetMonthlyBudget |
| 50009 | Duplicate name | sp_AddAccount, sp_UpdateAccount, sp_AddCategory, sp_UpdateCategory |
| 50010 | Invalid account type | sp_AddAccount, sp_UpdateAccount |
| 50011 | Email already registered | sp_RegisterAdmin |
| 50012 | Invalid category type (or transaction type) | sp_AddCategory, sp_RecordTransaction |
| 50013 | Account still has money | sp_ArchiveAccount |

The app (`Data/BusinessRuleException.cs`) turns SQL Server error numbers 50000 to 50999 into a `BusinessRuleException` with the procedure's message. It also maps the built-in errors 2627 and 2601 (UNIQUE) to "That record already exists." and 547 (CHECK or FOREIGN KEY) to "The database rejected this change because it breaks a data rule."
