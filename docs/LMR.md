# Logical Model Representation (LMR) - Finance Tracker

This document describes the logical model of database `FinanceTrackerDb` on Microsoft SQL Server 2022: the 6 tables, their keys, how they relate, why the design is in Third Normal Form (3NF), and the one planned exception. Column sizes, defaults and full constraint rules are in [DDR.md](DDR.md). The views and stored procedures are explained in [SP_EXPLANATION.md](SP_EXPLANATION.md). The diagram on its own is in [ERD.md](ERD.md).

The Finance Tracker is for individuals and small businesses. Every user is an Admin with full access to their own data. All rules, checks and balance math run inside SQL Server through constraints, views and stored procedures. The Blazor app reaches the database only through repositories that use Dapper.

## 1. Entity-relationship diagram

![Finance Tracker ERD](ERD.svg)

```mermaid
erDiagram
    Admins ||--o{ Accounts : owns
    Admins ||--o{ Transactions : records
    Admins ||--o{ Transfers : makes
    Admins ||--o{ Budgets : sets
    Accounts ||--o{ Transactions : holds
    Accounts ||--o{ Transfers : "from (FromAccountId)"
    Accounts ||--o{ Transfers : "to (ToAccountId)"
    Categories ||--o{ Transactions : groups
    Categories ||--o{ Budgets : limits

    Admins {
        INT Id PK
        NVARCHAR(100) FullName
        NVARCHAR(150) Email UK
        NVARCHAR(256) PasswordHash
        DATETIME CreatedAt
    }
    Accounts {
        INT Id PK
        INT AdminId FK, UK
        NVARCHAR(100) Name UK
        NVARCHAR(20) AccountType
        DECIMAL(18-2) Balance
        BIT IsActive
        DATETIME CreatedAt
    }
    Categories {
        INT Id PK
        NVARCHAR(50) Name UK
        NVARCHAR(10) CategoryType UK
        NVARCHAR(200) Description "NULL"
    }
    Transactions {
        INT Id PK
        INT AccountId FK
        INT CategoryId FK
        INT AdminId FK
        NVARCHAR(10) TransactionType
        DECIMAL(18-2) Amount
        DATE TransactionDate
        NVARCHAR(250) Notes "NULL"
        DATETIME CreatedAt
    }
    Transfers {
        INT Id PK
        INT FromAccountId FK
        INT ToAccountId FK
        INT AdminId FK
        DECIMAL(18-2) Amount
        DATE TransferDate
        NVARCHAR(250) Notes "NULL"
        DATETIME CreatedAt
    }
    Budgets {
        INT Id PK
        INT CategoryId FK, UK
        INT AdminId FK, UK
        TINYINT BudgetMonth UK
        SMALLINT BudgetYear UK
        DECIMAL(18-2) LimitAmount
        DATETIME CreatedAt
    }
```

`DECIMAL(18-2)` in the Mermaid block means `DECIMAL(18,2)`; Mermaid does not accept a comma in a type.

## 2. Relational schema

Primary keys are **bold**, foreign keys are in *italics* with the table they point to.

- **Admins** (**Id**, FullName, Email, PasswordHash, CreatedAt)
- **Accounts** (**Id**, *AdminId* → Admins, Name, AccountType, Balance, IsActive, CreatedAt)
- **Categories** (**Id**, Name, CategoryType, Description)
- **Transactions** (**Id**, *AccountId* → Accounts, *CategoryId* → Categories, *AdminId* → Admins, TransactionType, Amount, TransactionDate, Notes, CreatedAt)
- **Transfers** (**Id**, *FromAccountId* → Accounts, *ToAccountId* → Accounts, *AdminId* → Admins, Amount, TransferDate, Notes, CreatedAt)
- **Budgets** (**Id**, *CategoryId* → Categories, *AdminId* → Admins, BudgetMonth, BudgetYear, LimitAmount, CreatedAt)

Candidate keys besides `Id`:

| Table | Alternate key (UNIQUE constraint) |
|---|---|
| Admins | Email (UQ_Admins_Email) |
| Accounts | AdminId + Name (UQ_Accounts_AdminId_Name) |
| Categories | Name + CategoryType (UQ_Categories_Name_CategoryType) |
| Budgets | AdminId + CategoryId + BudgetMonth + BudgetYear (UQ_Budgets_Admin_Cat_Month) |

## 3. The tables and why each one exists

| Table | Why it exists |
|---|---|
| Admins | The people who sign in. Every entry, transfer, account and budget must say who owns it, so each Admin sees only their own data. The password is stored as a PBKDF2 hash, never as text. |
| Accounts | The money sources of an Admin: Cash, Bank, E-Wallet or Savings. Holds the current balance (see section 5). |
| Categories | Labels such as Food or Salary. Each is INCOME or EXPENSE. One shared list, so a category name is stored once and reused by many entries and budgets. |
| Transactions | One row for each income or expense entry: which account, which category, how much, which day. |
| Transfers | One row for each move of money between two accounts of the same Admin. |
| Budgets | A monthly spending limit for one expense category of one Admin. |

## 4. Relationships and cardinality

All relationships are one-to-many. The parent side is always exactly one (every foreign key column is NOT NULL). The child side is zero or many.

| Relationship | Cardinality | Foreign key | Notes |
|---|---|---|---|
| Admins to Accounts | 1 to 0..* | FK_Accounts_Admins | An Admin can have no accounts yet |
| Admins to Transactions | 1 to 0..* | FK_Transactions_Admins | |
| Accounts to Transactions | 1 to 0..* | FK_Transactions_Accounts | |
| Categories to Transactions | 1 to 0..* | FK_Transactions_Categories | |
| Admins to Transfers | 1 to 0..* | FK_Transfers_Admins | |
| Accounts to Transfers (From) | 1 to 0..* | FK_Transfers_Accounts_From | Source account |
| Accounts to Transfers (To) | 1 to 0..* | FK_Transfers_Accounts_To | Destination account. CK_Transfers_DifferentAccounts keeps From and To apart |
| Admins to Budgets | 1 to 0..* | FK_Budgets_Admins | |
| Categories to Budgets | 1 to 0..* | FK_Budgets_Categories | At most one budget per Admin, category and month (UQ_Budgets_Admin_Cat_Month) |

Transactions and Budgets each carry `AdminId` as well as a link to an account or category. The procedures check that the account belongs to the same Admin (`WHERE Id = @AccountId AND AdminId = @AdminId`), so a row can never point to another Admin's account.

## 5. Normalization

### 5.1 First Normal Form (1NF)

- Every column holds one value. There are no lists such as "Account1, Account2" and no comma-separated tags.
- Many entries for one account are many rows in Transactions, not repeated columns in Accounts.
- Every table has a primary key (`Id`), so every row can be told apart.

### 5.2 Second Normal Form (2NF)

- Every primary key is a single column (`Id`), so no column can depend on only part of the key.
- The composite UNIQUE keys (for example AdminId + CategoryId + BudgetMonth + BudgetYear in Budgets) are also full keys for the other columns: `LimitAmount` depends on the whole combination, not on the category alone or the month alone.

### 5.3 Third Normal Form (3NF)

Every non-key column depends only on the key of its own table:

- The category name and type live in Categories. Transactions and Budgets store only `CategoryId`.
- The account name and type live in Accounts. Transactions and Transfers store only the account Ids.
- The Admin's name and email live in Admins. Other tables store only `AdminId`.
- The views join these tables back together for display (`AccountName`, `CategoryName`, `AdminName`), so no name is copied into a second table.

### 5.4 Derived values are computed, not stored

These values are worked out every time they are read, inside the views. They are never saved, so they cannot get out of date:

| Value | Computed in | Formula |
|---|---|---|
| SignedAmount | vw_TransactionDetails | `+Amount` for INCOME, `-Amount` for EXPENSE |
| TransactionMonth, TransactionYear | vw_TransactionDetails | `MONTH(TransactionDate)`, `YEAR(TransactionDate)` |
| TransactionCount, TransferCount, LastActivityDate | vw_AccountSummary | counts and latest dates from Transactions and Transfers |
| SpentAmount | vw_MonthlyBudgetStatus | sum of EXPENSE amounts for the same Admin, category, month and year |
| RemainingAmount | vw_MonthlyBudgetStatus | `LimitAmount - SpentAmount` |
| PercentUsed | vw_MonthlyBudgetStatus | `SpentAmount * 100 / LimitAmount`, rounded to 2 places |
| BudgetStatus | vw_MonthlyBudgetStatus | `Over Limit` at 100% or more, `Near Limit` at 80% or more, otherwise `On Track` |
| UsageCount | vw_CategoryList | number of entries per category |
| Monthly income, expenses, net savings | sp_GetDashboardSummary | sums over Transactions for the chosen month |

### 5.5 The one planned redundancy: Accounts.Balance

`Accounts.Balance` could be computed from the opening balance plus income, minus expenses, minus transfers out, plus transfers in. Storing it breaks strict 3NF, because it depends on rows in other tables. It is stored on purpose:

- **The balance check needs one locked value.** `sp_RecordTransaction` and `sp_TransferFunds` lock the account row with `UPDLOCK, HOLDLOCK`, compare the amount with `Balance`, and update it in the same transaction. Two expenses saved at the same moment cannot both pass the check. Summing all history inside the lock would be slower and harder to protect.
- **Reads stay cheap.** The dashboard and the Accounts page read the balance without adding up every entry.
- **There is no separate opening-balance row.** `sp_AddAccount` writes the starting amount straight into `Balance`.

How the redundancy is kept correct:

| Safeguard | How |
|---|---|
| Only three procedures change it | `sp_AddAccount` (opening balance), `sp_RecordTransaction` (+ income, - expense), `sp_TransferFunds` (- source, + destination). `sp_UpdateAccount` has no balance parameter. The app never runs UPDATE on a table. |
| All or nothing | The insert of the entry or transfer and the balance update run in one transaction with `SET XACT_ABORT ON`. Any error rolls both back. |
| Last guard | `CK_Accounts_Balance CHECK (Balance >= 0)`. Even if a procedure had a bug, SQL Server would refuse a negative balance. |

## 6. Design decisions

### 6.1 Transfers are a separate table

A transfer is not income and not spending. If it were stored in Transactions as one expense and one income, monthly totals and budgets would count it, and the two halves could get out of step. A separate table:

- keeps monthly income, expenses and budget spending correct without filtering (vw_MonthlyBudgetStatus and sp_GetDashboardSummary read only Transactions);
- stores one row with both sides (`FromAccountId`, `ToAccountId`), so a half-transfer cannot exist;
- needs no category, so Transactions can keep `CategoryId` NOT NULL;
- can enforce `CK_Transfers_DifferentAccounts (FromAccountId <> ToAccountId)` directly.

### 6.2 Soft delete with IsActive

Accounts are never deleted. `sp_ArchiveAccount` sets `IsActive = 0`, and only when the balance is zero (error 50013 otherwise). Past entries and transfers keep pointing at the account, so history stays complete. vw_AccountSummary shows only active accounts. vw_TransactionDetails still shows entries of archived accounts and exposes `AccountIsActive`. An archived account keeps its name, so `UQ_Accounts_AdminId_Name` blocks a new account with the same name.

Budgets are the only rows that are deleted (`sp_DeleteBudget`). A budget holds no history; nothing points to it.

### 6.3 No cascades

No foreign key uses `ON DELETE CASCADE` or `ON UPDATE CASCADE`. Reasons:

- Deleting an Admin or an account must never wipe financial history by accident.
- Transfers has two foreign keys to Accounts. SQL Server rejects two cascade paths to the same table, so cascades would not even be possible there.
- Primary keys are IDENTITY values and never change, so update cascades are not needed.

### 6.4 Shared category list

Categories has no `AdminId`. Every Admin uses the same list, which keeps category names consistent and avoids copies such as "Food" and "food" per user. A category's type cannot change after creation (`sp_UpdateCategory` has no type parameter), so old entries never change meaning.

### 6.5 Amounts are always positive

`Amount` is positive in both Transactions and Transfers (CHECK `Amount > 0`). The direction comes from `TransactionType` or from the From/To columns. This removes the chance of a negative expense being counted as income.
