# Entity-relationship diagram (ERD) - Finance Tracker

Database `FinanceTrackerDb` on Microsoft SQL Server 2022: 6 tables and 9 foreign keys, built by `database/02_tables.sql`. The drawn version is [ERD.svg](ERD.svg).

![Finance Tracker ERD](ERD.svg)

The Mermaid version below shows the same tables, keys and relationships.

```mermaid
erDiagram
    Admins ||--o{ Accounts : "owns (FK_Accounts_Admins)"
    Admins ||--o{ Transactions : "records (FK_Transactions_Admins)"
    Admins ||--o{ Transfers : "makes (FK_Transfers_Admins)"
    Admins ||--o{ Budgets : "sets (FK_Budgets_Admins)"
    Accounts ||--o{ Transactions : "holds (FK_Transactions_Accounts)"
    Accounts ||--o{ Transfers : "sends (FK_Transfers_Accounts_From)"
    Accounts ||--o{ Transfers : "receives (FK_Transfers_Accounts_To)"
    Categories ||--o{ Transactions : "groups (FK_Transactions_Categories)"
    Categories ||--o{ Budgets : "limits (FK_Budgets_Categories)"

    Admins {
        INT Id PK "IDENTITY(1,1)"
        NVARCHAR(100) FullName
        NVARCHAR(150) Email UK "CK_Admins_Email"
        NVARCHAR(256) PasswordHash "PBKDF2 hash"
        DATETIME CreatedAt "DEFAULT GETDATE()"
    }
    Accounts {
        INT Id PK "IDENTITY(1,1)"
        INT AdminId FK, UK "UQ with Name"
        NVARCHAR(100) Name UK "UQ with AdminId"
        NVARCHAR(20) AccountType "Cash, Bank, E-Wallet, Savings"
        DECIMAL(18-2) Balance "DEFAULT 0, CHECK >= 0"
        BIT IsActive "DEFAULT 1"
        DATETIME CreatedAt "DEFAULT GETDATE()"
    }
    Categories {
        INT Id PK "IDENTITY(1,1)"
        NVARCHAR(50) Name UK "UQ with CategoryType"
        NVARCHAR(10) CategoryType UK "INCOME or EXPENSE"
        NVARCHAR(200) Description "NULL"
    }
    Transactions {
        INT Id PK "IDENTITY(1,1)"
        INT AccountId FK
        INT CategoryId FK
        INT AdminId FK
        NVARCHAR(10) TransactionType "INCOME or EXPENSE"
        DECIMAL(18-2) Amount "CHECK > 0"
        DATE TransactionDate "DEFAULT today"
        NVARCHAR(250) Notes "NULL"
        DATETIME CreatedAt "DEFAULT GETDATE()"
    }
    Transfers {
        INT Id PK "IDENTITY(1,1)"
        INT FromAccountId FK "CHECK <> ToAccountId"
        INT ToAccountId FK
        INT AdminId FK
        DECIMAL(18-2) Amount "CHECK > 0"
        DATE TransferDate "DEFAULT today"
        NVARCHAR(250) Notes "NULL"
        DATETIME CreatedAt "DEFAULT GETDATE()"
    }
    Budgets {
        INT Id PK "IDENTITY(1,1)"
        INT CategoryId FK, UK
        INT AdminId FK, UK
        TINYINT BudgetMonth UK "CHECK 1 to 12"
        SMALLINT BudgetYear UK "CHECK >= 2020"
        DECIMAL(18-2) LimitAmount "CHECK > 0"
        DATETIME CreatedAt "DEFAULT GETDATE()"
    }
```

Mermaid does not allow a comma inside a type name, so `DECIMAL(18-2)` in the Mermaid block means `DECIMAL(18,2)`.

## Legend

| Mark | Meaning |
|---|---|
| PK | Primary key. Every table uses `Id INT IDENTITY(1,1)` |
| FK | Foreign key. Every foreign key uses NO ACTION (no cascades) |
| UQ / UK | Column is part of a UNIQUE constraint. Mermaid writes it as `UK` |
| Two bars on a line (`\|\|`) | Exactly one row on this side (the parent) |
| Circle and crow's foot (`o{`) | Zero or many rows on this side (the child) |

## Relationships

| Parent | Child | Foreign key | Cardinality | Meaning |
|---|---|---|---|---|
| Admins | Accounts | FK_Accounts_Admins (AdminId) | 1 to 0..* | An Admin owns many accounts |
| Admins | Transactions | FK_Transactions_Admins (AdminId) | 1 to 0..* | An Admin records many entries |
| Admins | Transfers | FK_Transfers_Admins (AdminId) | 1 to 0..* | An Admin makes many transfers |
| Admins | Budgets | FK_Budgets_Admins (AdminId) | 1 to 0..* | An Admin sets many monthly limits |
| Accounts | Transactions | FK_Transactions_Accounts (AccountId) | 1 to 0..* | An account holds many entries |
| Accounts | Transfers | FK_Transfers_Accounts_From (FromAccountId) | 1 to 0..* | An account is the source of many transfers |
| Accounts | Transfers | FK_Transfers_Accounts_To (ToAccountId) | 1 to 0..* | An account is the destination of many transfers |
| Categories | Transactions | FK_Transactions_Categories (CategoryId) | 1 to 0..* | A category groups many entries |
| Categories | Budgets | FK_Budgets_Categories (CategoryId) | 1 to 0..* | A category has one limit per Admin per month (UQ_Budgets_Admin_Cat_Month) |

Categories has no `AdminId`: it is one shared list for all Admins. The logical model and the normalization notes are in [LMR.md](LMR.md). Column details are in [DDR.md](DDR.md).
