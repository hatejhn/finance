/* =====================================================================
   Finance Tracker - Script 02: Tables and constraints
   ---------------------------------------------------------------------
   Six normalized tables (3NF):
       Admins 1---* Accounts 1---* Transactions *---1 Categories
       Admins 1---* Transfers  (two FKs to Accounts: From / To)
       Admins 1---* Budgets   *---1 Categories

   Constraint naming convention:
       PK_<Table>                 Primary key
       FK_<Child>_<Parent>[_Role] Foreign key
       UQ_<Table>_<Columns>       Unique
       DF_<Table>_<Column>        Default
       CK_<Table>_<Rule>          Check

   No foreign key uses ON DELETE CASCADE. Accounts are archived with
   IsActive = 0 instead of being deleted, so history is never lost and
   SQL Server never rejects the design for multiple cascade paths.
   ===================================================================== */
USE FinanceTrackerDb;
GO

/* ---------------------------------------------------------------------
   Admins: every registered user is an Admin with full access.
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'dbo.Admins', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.Admins
    (
        Id            INT            IDENTITY(1,1) NOT NULL,
        FullName      NVARCHAR(100)  NOT NULL,
        Email         NVARCHAR(150)  NOT NULL,
        PasswordHash  NVARCHAR(256)  NOT NULL,   -- PBKDF2 hash, never plain text
        CreatedAt     DATETIME       NOT NULL CONSTRAINT DF_Admins_CreatedAt DEFAULT (GETDATE()),

        CONSTRAINT PK_Admins       PRIMARY KEY (Id),
        CONSTRAINT UQ_Admins_Email UNIQUE (Email),
        CONSTRAINT CK_Admins_Email CHECK (Email LIKE N'%_@_%._%')
    );
END
GO

/* ---------------------------------------------------------------------
   Accounts: money sources (Cash, Bank, E-Wallet, Savings).
   Balance is maintained only by stored procedures.
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'dbo.Accounts', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.Accounts
    (
        Id           INT            IDENTITY(1,1) NOT NULL,
        AdminId      INT            NOT NULL,
        Name         NVARCHAR(100)  NOT NULL,
        AccountType  NVARCHAR(20)   NOT NULL,
        Balance      DECIMAL(18,2)  NOT NULL CONSTRAINT DF_Accounts_Balance   DEFAULT (0),
        IsActive     BIT            NOT NULL CONSTRAINT DF_Accounts_IsActive  DEFAULT (1),
        CreatedAt    DATETIME       NOT NULL CONSTRAINT DF_Accounts_CreatedAt DEFAULT (GETDATE()),

        CONSTRAINT PK_Accounts              PRIMARY KEY (Id),
        CONSTRAINT FK_Accounts_Admins       FOREIGN KEY (AdminId) REFERENCES dbo.Admins (Id),
        CONSTRAINT UQ_Accounts_AdminId_Name UNIQUE (AdminId, Name),
        CONSTRAINT CK_Accounts_Balance      CHECK (Balance >= 0),
        CONSTRAINT CK_Accounts_AccountType  CHECK (AccountType IN (N'Cash', N'Bank', N'E-Wallet', N'Savings'))
    );
END
GO

/* ---------------------------------------------------------------------
   Categories: shared list used to group Income or Expense entries.
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'dbo.Categories', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.Categories
    (
        Id            INT            IDENTITY(1,1) NOT NULL,
        Name          NVARCHAR(50)   NOT NULL,
        CategoryType  NVARCHAR(10)   NOT NULL,
        Description   NVARCHAR(200)  NULL,

        CONSTRAINT PK_Categories                   PRIMARY KEY (Id),
        CONSTRAINT UQ_Categories_Name_CategoryType UNIQUE (Name, CategoryType),
        CONSTRAINT CK_Categories_CategoryType      CHECK (CategoryType IN (N'INCOME', N'EXPENSE'))
    );
END
GO

/* ---------------------------------------------------------------------
   Transactions: income and expense entries.
   Transfers are kept in their own table so they never count as
   income or spending.
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'dbo.Transactions', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.Transactions
    (
        Id               INT            IDENTITY(1,1) NOT NULL,
        AccountId        INT            NOT NULL,
        CategoryId       INT            NOT NULL,
        AdminId          INT            NOT NULL,
        TransactionType  NVARCHAR(10)   NOT NULL,
        Amount           DECIMAL(18,2)  NOT NULL,
        TransactionDate  DATE           NOT NULL CONSTRAINT DF_Transactions_TransactionDate DEFAULT (CAST(GETDATE() AS DATE)),
        Notes            NVARCHAR(250)  NULL,
        CreatedAt        DATETIME       NOT NULL CONSTRAINT DF_Transactions_CreatedAt       DEFAULT (GETDATE()),

        CONSTRAINT PK_Transactions                 PRIMARY KEY (Id),
        CONSTRAINT FK_Transactions_Accounts        FOREIGN KEY (AccountId)  REFERENCES dbo.Accounts (Id),
        CONSTRAINT FK_Transactions_Categories      FOREIGN KEY (CategoryId) REFERENCES dbo.Categories (Id),
        CONSTRAINT FK_Transactions_Admins          FOREIGN KEY (AdminId)    REFERENCES dbo.Admins (Id),
        CONSTRAINT CK_Transactions_Amount          CHECK (Amount > 0),
        CONSTRAINT CK_Transactions_TransactionType CHECK (TransactionType IN (N'INCOME', N'EXPENSE'))
    );
END
GO

/* ---------------------------------------------------------------------
   Transfers: money moved between two accounts of the same Admin.
   Two foreign keys point back to Accounts (source and destination).
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'dbo.Transfers', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.Transfers
    (
        Id             INT            IDENTITY(1,1) NOT NULL,
        FromAccountId  INT            NOT NULL,
        ToAccountId    INT            NOT NULL,
        AdminId        INT            NOT NULL,
        Amount         DECIMAL(18,2)  NOT NULL,
        TransferDate   DATE           NOT NULL CONSTRAINT DF_Transfers_TransferDate DEFAULT (CAST(GETDATE() AS DATE)),
        Notes          NVARCHAR(250)  NULL,
        CreatedAt      DATETIME       NOT NULL CONSTRAINT DF_Transfers_CreatedAt    DEFAULT (GETDATE()),

        CONSTRAINT PK_Transfers                  PRIMARY KEY (Id),
        CONSTRAINT FK_Transfers_Accounts_From    FOREIGN KEY (FromAccountId) REFERENCES dbo.Accounts (Id),
        CONSTRAINT FK_Transfers_Accounts_To      FOREIGN KEY (ToAccountId)   REFERENCES dbo.Accounts (Id),
        CONSTRAINT FK_Transfers_Admins           FOREIGN KEY (AdminId)       REFERENCES dbo.Admins (Id),
        CONSTRAINT CK_Transfers_Amount           CHECK (Amount > 0),
        CONSTRAINT CK_Transfers_DifferentAccounts CHECK (FromAccountId <> ToAccountId)
    );
END
GO

/* ---------------------------------------------------------------------
   Budgets: one monthly spending limit per Admin, Category, month, year.
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'dbo.Budgets', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.Budgets
    (
        Id           INT            IDENTITY(1,1) NOT NULL,
        CategoryId   INT            NOT NULL,
        AdminId      INT            NOT NULL,
        BudgetMonth  TINYINT        NOT NULL,
        BudgetYear   SMALLINT       NOT NULL,
        LimitAmount  DECIMAL(18,2)  NOT NULL,
        CreatedAt    DATETIME       NOT NULL CONSTRAINT DF_Budgets_CreatedAt DEFAULT (GETDATE()),

        CONSTRAINT PK_Budgets                 PRIMARY KEY (Id),
        CONSTRAINT FK_Budgets_Categories      FOREIGN KEY (CategoryId) REFERENCES dbo.Categories (Id),
        CONSTRAINT FK_Budgets_Admins          FOREIGN KEY (AdminId)    REFERENCES dbo.Admins (Id),
        CONSTRAINT UQ_Budgets_Admin_Cat_Month UNIQUE (AdminId, CategoryId, BudgetMonth, BudgetYear),
        CONSTRAINT CK_Budgets_LimitAmount     CHECK (LimitAmount > 0),
        CONSTRAINT CK_Budgets_BudgetMonth     CHECK (BudgetMonth BETWEEN 1 AND 12),
        CONSTRAINT CK_Budgets_BudgetYear      CHECK (BudgetYear >= 2020)
    );
END
GO

/* ---------------------------------------------------------------------
   Supporting indexes on foreign keys and common filters.
   SQL Server does not index foreign keys automatically.
   --------------------------------------------------------------------- */
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_Transactions_Admin_Date')
    CREATE INDEX IX_Transactions_Admin_Date ON dbo.Transactions (AdminId, TransactionDate) INCLUDE (TransactionType, Amount, CategoryId, AccountId);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_Transactions_AccountId')
    CREATE INDEX IX_Transactions_AccountId ON dbo.Transactions (AccountId);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_Transactions_CategoryId')
    CREATE INDEX IX_Transactions_CategoryId ON dbo.Transactions (CategoryId);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_Transfers_Admin_Date')
    CREATE INDEX IX_Transfers_Admin_Date ON dbo.Transfers (AdminId, TransferDate);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_Transfers_FromAccountId')
    CREATE INDEX IX_Transfers_FromAccountId ON dbo.Transfers (FromAccountId);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_Transfers_ToAccountId')
    CREATE INDEX IX_Transfers_ToAccountId ON dbo.Transfers (ToAccountId);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_Budgets_CategoryId')
    CREATE INDEX IX_Budgets_CategoryId ON dbo.Budgets (CategoryId);
GO
