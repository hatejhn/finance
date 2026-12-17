/* =====================================================================
   Finance Tracker - Database tests
   ---------------------------------------------------------------------
   Automated checks for the tables, constraints, views and stored
   procedures in scripts 01-05. Prints one PASS or FAIL line per test
   and a summary. If any test fails, the script ends with RAISERROR so
   sqlcmd -b returns a non-zero exit code.

   How to run
       make test-db
   or, by hand (the Makefile copies the file into the db container first,
   because only the db-init container mounts ./database at /database):
       docker compose cp database/tests.sql db:/tmp/tests.sql
       docker compose exec db bash -c '/opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -b -i /tmp/tests.sql'
   Inside a container that mounts ./database at /database:
       /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -b -i /database/tests.sql

   The data is left as it was
   --------------------------
   Run this when nobody is using the app. The script needs the sample
   data from 05_seed.sql (the demo admin admin@financetracker.local).

   SQL Server facts this script is built around:
   1. The procedures use SET XACT_ABORT ON and their own
      BEGIN TRAN / COMMIT / ROLLBACK. A ROLLBACK inside a procedure
      rolls back EVERY open transaction, including one the caller
      started, and @@TRANCOUNT drops to 0. A COMMIT inside a procedure
      only lowers @@TRANCOUNT by one, so the caller can still roll back.
   2. A table variable (@Results) is not affected by ROLLBACK, so test
      results survive even when the data changes are undone.
   3. Identity values used inside a rolled-back transaction are not
      given back. Part 6 reseeds each table to its highest Id, so the
      next real row gets the next number with no gap.

   Structure
       Part 1  Read-only checks on the current data (views, totals)
       Part 2  Constraint tests: direct INSERTs that must be rejected
       Part 3  Procedure calls that must fail with a given error number
       Part 4  Procedure calls that must succeed, inside one outer
               transaction that is rolled back at the end
       Part 5  Check that the data is exactly as it was before
       Part 6  Reseed identities, print results, fail if needed

   Parts 2 and 3 run OUTSIDE the outer transaction. Each test there gets
   its own short "guard" transaction that is always rolled back:
     - if the test passes, the error already undid the work (or the
       procedure rolled back its own transaction, and the guard too);
     - if the test fails because a bad row was accepted, the guard
       rollback removes that row, so no bad data is ever kept.

   The whole test is ONE batch (no GO after the USE), because a table
   variable only lives for one batch.
   ===================================================================== */
USE FinanceTrackerDb;
GO

SET NOCOUNT ON;
-- OFF on purpose: a rejected INSERT then only cancels that one statement,
-- and our own CATCH blocks decide what to do next.
SET XACT_ABORT OFF;

/* ---------------------------------------------------------------------
   Results table and shared variables
   --------------------------------------------------------------------- */
DECLARE @Results TABLE
(
    Id        INT IDENTITY(1,1) PRIMARY KEY,
    Section   NVARCHAR(40)   NOT NULL,
    TestName  NVARCHAR(200)  NOT NULL,
    Passed    BIT            NOT NULL,
    Detail    NVARCHAR(1000) NULL
);

-- Captures the one-row result of sp_GetDashboardSummary
DECLARE @Dash TABLE
(
    TotalBalance      DECIMAL(18,2),
    ActiveAccounts    INT,
    MonthlyIncome     DECIMAL(18,2),
    MonthlyExpenses   DECIMAL(18,2),
    NetSavings        DECIMAL(18,2),
    BudgetsNearLimit  INT,
    BudgetsOverLimit  INT,
    SummaryMonth      TINYINT,
    SummaryYear       SMALLINT
);

-- Captures procedures that return a single Id column
DECLARE @Ids TABLE (Id INT);
-- Captures sp_RecordTransaction (TransactionId, NewBalance)
DECLARE @Rec TABLE (TransactionId INT, NewBalance DECIMAL(18,2));

DECLARE @Today       DATE     = CAST(GETDATE() AS DATE);
DECLARE @M           TINYINT  = MONTH(@Today);
DECLARE @Y           SMALLINT = YEAR(@Today);
DECLARE @MonthStart  DATE     = DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1);
DECLARE @NextMonth   DATE     = DATEADD(MONTH, 1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));

DECLARE @Err     INT;
DECLARE @ErrMsg  NVARCHAR(4000);
DECLARE @Cnt     INT;
DECLARE @Cnt2    INT;
DECLARE @Bal     DECIMAL(18,2);
DECLARE @Bal2    DECIMAL(18,2);
DECLARE @Amt     DECIMAL(18,2);
DECLARE @Sum     DECIMAL(18,2);
DECLARE @Sum2    DECIMAL(18,2);

/* ---------------------------------------------------------------------
   Sample data the tests use
   --------------------------------------------------------------------- */
DECLARE @DemoAdmin       INT = (SELECT Id FROM dbo.Admins WHERE Email = N'admin@financetracker.local');

-- Active account with the smallest balance (used for "not enough money")
DECLARE @AccountId       INT = (SELECT TOP (1) Id FROM dbo.Accounts
                                WHERE AdminId = @DemoAdmin AND IsActive = 1
                                ORDER BY Balance, Id);
-- A second active account (used as the other side of a transfer)
DECLARE @OtherAccountId  INT = (SELECT TOP (1) Id FROM dbo.Accounts
                                WHERE AdminId = @DemoAdmin AND IsActive = 1 AND Id <> @AccountId
                                ORDER BY Id);
-- An active account that holds money (used for the archive check)
DECLARE @FundedAccountId INT = (SELECT TOP (1) Id FROM dbo.Accounts
                                WHERE AdminId = @DemoAdmin AND IsActive = 1 AND Balance > 0
                                ORDER BY Balance DESC, Id);
DECLARE @IncomeCat       INT = (SELECT TOP (1) Id FROM dbo.Categories WHERE CategoryType = N'INCOME'  ORDER BY Id);
DECLARE @ExpenseCat      INT = (SELECT TOP (1) Id FROM dbo.Categories WHERE CategoryType = N'EXPENSE' ORDER BY Id);

IF @DemoAdmin IS NULL OR @AccountId IS NULL OR @OtherAccountId IS NULL
   OR @FundedAccountId IS NULL OR @IncomeCat IS NULL OR @ExpenseCat IS NULL
BEGIN
    -- THROW ends the batch; -b turns it into a non-zero exit code.
    ;THROW 50100, N'Sample data not found. Run 05_seed.sql (or make reset) before the tests.', 1;
END

/* ---------------------------------------------------------------------
   Fingerprint of the data before any test runs.
   Part 5 compares against it to prove nothing was changed.
   --------------------------------------------------------------------- */
DECLARE @SnapStart NVARCHAR(1000) = CONCAT(
    (SELECT COUNT(*) FROM dbo.Admins), N'|',
    (SELECT COUNT(*) FROM dbo.Accounts), N'|',
    (SELECT COUNT(*) FROM dbo.Categories), N'|',
    (SELECT COUNT(*) FROM dbo.Transactions), N'|',
    (SELECT COUNT(*) FROM dbo.Transfers), N'|',
    (SELECT COUNT(*) FROM dbo.Budgets), N'|',
    (SELECT SUM(Balance) FROM dbo.Accounts), N'|',
    (SELECT CHECKSUM_AGG(CHECKSUM(Id, Balance, IsActive, Name, AccountType)) FROM dbo.Accounts), N'|',
    (SELECT CHECKSUM_AGG(CHECKSUM(Id, LimitAmount)) FROM dbo.Budgets));
DECLARE @SnapNow NVARCHAR(1000);

RAISERROR(N'Finance Tracker database tests', 0, 1) WITH NOWAIT;


/* =====================================================================
   PART 1 - Read-only checks on the current data
   Nothing is written here.
   ===================================================================== */
RAISERROR(N'Part 1: read-only checks', 0, 1) WITH NOWAIT;

-- 1.1 All database objects exist
SET @Cnt = (SELECT COUNT(*) FROM sys.tables
            WHERE schema_id = SCHEMA_ID(N'dbo')
              AND name IN (N'Admins', N'Accounts', N'Categories', N'Transactions', N'Transfers', N'Budgets'));
INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Schema', N'All 6 tables exist', CASE WHEN @Cnt = 6 THEN 1 ELSE 0 END, CONCAT(N'Found ', @Cnt));

SET @Cnt = (SELECT COUNT(*) FROM sys.views
            WHERE schema_id = SCHEMA_ID(N'dbo')
              AND name IN (N'vw_AccountSummary', N'vw_TransactionDetails', N'vw_TransferHistory',
                           N'vw_MonthlyBudgetStatus', N'vw_CategoryList'));
INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Schema', N'All 5 views exist', CASE WHEN @Cnt = 5 THEN 1 ELSE 0 END, CONCAT(N'Found ', @Cnt));

SET @Cnt = (SELECT COUNT(*) FROM sys.procedures
            WHERE schema_id = SCHEMA_ID(N'dbo')
              AND name IN (N'sp_RegisterAdmin', N'sp_GetAdminForLogin', N'sp_AddAccount', N'sp_UpdateAccount',
                           N'sp_ArchiveAccount', N'sp_AddCategory', N'sp_UpdateCategory', N'sp_RecordTransaction',
                           N'sp_TransferFunds', N'sp_SetMonthlyBudget', N'sp_DeleteBudget', N'sp_GetDashboardSummary'));
INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Schema', N'All 12 stored procedures exist', CASE WHEN @Cnt = 12 THEN 1 ELSE 0 END, CONCAT(N'Found ', @Cnt));

-- 1.2 No account balance is negative
SET @Cnt = (SELECT COUNT(*) FROM dbo.Accounts WHERE Balance < 0);
INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Integrity', N'Every account balance is zero or more', CASE WHEN @Cnt = 0 THEN 1 ELSE 0 END,
        CONCAT(@Cnt, N' account(s) below zero'));

-- 1.3 Each entry belongs to the same Admin as its account,
--     and its category type matches the entry type
SET @Cnt = (SELECT COUNT(*)
            FROM dbo.Transactions AS t
            JOIN dbo.Accounts   AS a ON a.Id = t.AccountId
            JOIN dbo.Categories AS c ON c.Id = t.CategoryId
            WHERE t.AdminId <> a.AdminId OR c.CategoryType <> t.TransactionType);
INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Integrity', N'Every entry matches its account owner and category type', CASE WHEN @Cnt = 0 THEN 1 ELSE 0 END,
        CONCAT(@Cnt, N' mismatched entr(ies)'));

-- 1.4 Both accounts of a transfer belong to the Admin who made it
SET @Cnt = (SELECT COUNT(*)
            FROM dbo.Transfers AS tr
            JOIN dbo.Accounts AS fa ON fa.Id = tr.FromAccountId
            JOIN dbo.Accounts AS ta ON ta.Id = tr.ToAccountId
            WHERE fa.AdminId <> tr.AdminId OR ta.AdminId <> tr.AdminId);
INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Integrity', N'Every transfer stays inside one Admin''s accounts', CASE WHEN @Cnt = 0 THEN 1 ELSE 0 END,
        CONCAT(@Cnt, N' mismatched transfer(s)'));

-- 1.5 vw_AccountSummary shows exactly the active accounts, with correct counts
SET @Cnt  = (SELECT COUNT(*) FROM dbo.vw_AccountSummary);
SET @Cnt2 = (SELECT COUNT(*) FROM dbo.Accounts WHERE IsActive = 1);
INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Views', N'vw_AccountSummary lists every active account and no archived one',
        CASE WHEN @Cnt = @Cnt2
                  AND NOT EXISTS (SELECT 1 FROM dbo.vw_AccountSummary AS v
                                  JOIN dbo.Accounts AS a ON a.Id = v.AccountId WHERE a.IsActive = 0)
             THEN 1 ELSE 0 END,
        CONCAT(N'View rows ', @Cnt, N', active accounts ', @Cnt2));

SET @Cnt = (SELECT COUNT(*) FROM dbo.vw_AccountSummary AS v
            WHERE v.TransactionCount <> (SELECT COUNT(*) FROM dbo.Transactions AS t WHERE t.AccountId = v.AccountId)
               OR v.TransferCount    <> (SELECT COUNT(*) FROM dbo.Transfers  AS tr
                                         WHERE tr.FromAccountId = v.AccountId OR tr.ToAccountId = v.AccountId)
               OR v.Balance          <> (SELECT a.Balance FROM dbo.Accounts AS a WHERE a.Id = v.AccountId));
INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Views', N'vw_AccountSummary balance, entry count and transfer count match the tables',
        CASE WHEN @Cnt = 0 THEN 1 ELSE 0 END, CONCAT(@Cnt, N' row(s) differ'));

-- 1.6 vw_TransactionDetails has one row per entry and the right sign
SET @Cnt  = (SELECT COUNT(*) FROM dbo.vw_TransactionDetails);
SET @Cnt2 = (SELECT COUNT(*) FROM dbo.Transactions);
INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Views', N'vw_TransactionDetails has one row per entry', CASE WHEN @Cnt = @Cnt2 THEN 1 ELSE 0 END,
        CONCAT(N'View rows ', @Cnt, N', table rows ', @Cnt2));

SET @Cnt = (SELECT COUNT(*) FROM dbo.vw_TransactionDetails
            WHERE (TransactionType = N'INCOME'  AND SignedAmount <>  Amount)
               OR (TransactionType = N'EXPENSE' AND SignedAmount <> -Amount));
INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Views', N'vw_TransactionDetails SignedAmount is + for income and - for expense',
        CASE WHEN @Cnt = 0 THEN 1 ELSE 0 END, CONCAT(@Cnt, N' row(s) with the wrong sign'));

-- 1.7 vw_TransferHistory has one row per transfer
SET @Cnt  = (SELECT COUNT(*) FROM dbo.vw_TransferHistory);
SET @Cnt2 = (SELECT COUNT(*) FROM dbo.Transfers);
INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Views', N'vw_TransferHistory has one row per transfer', CASE WHEN @Cnt = @Cnt2 THEN 1 ELSE 0 END,
        CONCAT(N'View rows ', @Cnt, N', table rows ', @Cnt2));

-- 1.8 vw_CategoryList has every category, and usage adds up to all entries
SET @Cnt  = (SELECT COUNT(*) FROM dbo.vw_CategoryList);
SET @Cnt2 = (SELECT COUNT(*) FROM dbo.Categories);
INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Views', N'vw_CategoryList has every category and usage adds up to all entries',
        CASE WHEN @Cnt = @Cnt2
                  AND (SELECT ISNULL(SUM(UsageCount), 0) FROM dbo.vw_CategoryList) = (SELECT COUNT(*) FROM dbo.Transactions)
             THEN 1 ELSE 0 END,
        CONCAT(N'View rows ', @Cnt, N', table rows ', @Cnt2));

-- 1.9 vw_MonthlyBudgetStatus: SpentAmount equals the SUM of expense rows
SET @Cnt = (SELECT COUNT(*) FROM dbo.vw_MonthlyBudgetStatus AS v
            WHERE v.SpentAmount <> ISNULL((SELECT SUM(t.Amount)
                                           FROM dbo.Transactions AS t
                                           WHERE t.AdminId = v.AdminId
                                             AND t.CategoryId = v.CategoryId
                                             AND t.TransactionType = N'EXPENSE'
                                             AND YEAR(t.TransactionDate)  = v.BudgetYear
                                             AND MONTH(t.TransactionDate) = v.BudgetMonth), 0)
               OR v.RemainingAmount <> v.LimitAmount - v.SpentAmount);
INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Views', N'vw_MonthlyBudgetStatus SpentAmount equals the sum of expense entries',
        CASE WHEN @Cnt = 0 THEN 1 ELSE 0 END, CONCAT(@Cnt, N' budget(s) differ'));

-- 1.10 vw_MonthlyBudgetStatus labels follow the 80% / 100% thresholds
SET @Cnt = (SELECT COUNT(*) FROM dbo.vw_MonthlyBudgetStatus AS v
            WHERE v.BudgetStatus <> CASE WHEN v.SpentAmount >= v.LimitAmount        THEN N'Over Limit'
                                         WHEN v.SpentAmount >= v.LimitAmount * 0.80 THEN N'Near Limit'
                                         ELSE N'On Track' END);
INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Views', N'vw_MonthlyBudgetStatus labels follow the thresholds for every budget',
        CASE WHEN @Cnt = 0 THEN 1 ELSE 0 END, CONCAT(@Cnt, N' budget(s) with the wrong label'));

-- 1.11 sp_GetDashboardSummary agrees with the tables and views (demo admin, this month)
DELETE FROM @Dash;
INSERT INTO @Dash EXEC dbo.sp_GetDashboardSummary @AdminId = @DemoAdmin;

SET @Sum = (SELECT ISNULL(SUM(Balance), 0) FROM dbo.Accounts WHERE AdminId = @DemoAdmin AND IsActive = 1);
INSERT INTO @Results (Section, TestName, Passed, Detail)
SELECT N'Dashboard', N'TotalBalance equals the sum of active account balances',
       CASE WHEN d.TotalBalance = @Sum THEN 1 ELSE 0 END,
       CONCAT(N'Dashboard ', d.TotalBalance, N', accounts ', @Sum)
FROM @Dash AS d;

SET @Cnt = (SELECT COUNT(*) FROM dbo.Accounts WHERE AdminId = @DemoAdmin AND IsActive = 1);
INSERT INTO @Results (Section, TestName, Passed, Detail)
SELECT N'Dashboard', N'ActiveAccounts equals the number of active accounts',
       CASE WHEN d.ActiveAccounts = @Cnt THEN 1 ELSE 0 END,
       CONCAT(N'Dashboard ', d.ActiveAccounts, N', accounts ', @Cnt)
FROM @Dash AS d;

SET @Sum  = (SELECT ISNULL(SUM(Amount), 0) FROM dbo.vw_TransactionDetails
             WHERE AdminId = @DemoAdmin AND TransactionType = N'INCOME'
               AND TransactionDate >= @MonthStart AND TransactionDate < @NextMonth);
SET @Sum2 = (SELECT ISNULL(SUM(Amount), 0) FROM dbo.vw_TransactionDetails
             WHERE AdminId = @DemoAdmin AND TransactionType = N'EXPENSE'
               AND TransactionDate >= @MonthStart AND TransactionDate < @NextMonth);
INSERT INTO @Results (Section, TestName, Passed, Detail)
SELECT N'Dashboard', N'Monthly income, expenses and net savings match vw_TransactionDetails',
       CASE WHEN d.MonthlyIncome = @Sum AND d.MonthlyExpenses = @Sum2 AND d.NetSavings = @Sum - @Sum2 THEN 1 ELSE 0 END,
       CONCAT(N'Dashboard ', d.MonthlyIncome, N' / ', d.MonthlyExpenses, N', view ', @Sum, N' / ', @Sum2)
FROM @Dash AS d;

SET @Cnt  = (SELECT COUNT(*) FROM dbo.vw_MonthlyBudgetStatus
             WHERE AdminId = @DemoAdmin AND BudgetMonth = @M AND BudgetYear = @Y AND BudgetStatus = N'Near Limit');
SET @Cnt2 = (SELECT COUNT(*) FROM dbo.vw_MonthlyBudgetStatus
             WHERE AdminId = @DemoAdmin AND BudgetMonth = @M AND BudgetYear = @Y AND BudgetStatus = N'Over Limit');
INSERT INTO @Results (Section, TestName, Passed, Detail)
SELECT N'Dashboard', N'Near and over limit counts match vw_MonthlyBudgetStatus',
       CASE WHEN d.BudgetsNearLimit = @Cnt AND d.BudgetsOverLimit = @Cnt2 THEN 1 ELSE 0 END,
       CONCAT(N'Dashboard ', d.BudgetsNearLimit, N' / ', d.BudgetsOverLimit, N', view ', @Cnt, N' / ', @Cnt2)
FROM @Dash AS d;


/* =====================================================================
   PART 2 and PART 3 - Things that must be rejected
   ---------------------------------------------------------------------
   Each case is a small piece of SQL plus the error number we expect.
   The loop below runs every case the same way:
       BEGIN TRANSACTION            -- guard
       TRY   run the SQL
       CATCH remember ERROR_NUMBER() and ERROR_MESSAGE()
       ROLLBACK if a transaction is still open
   Error 547  = CHECK or FOREIGN KEY conflict
   Error 2627 = UNIQUE constraint violation
   Errors 50001-50013 = business rules THROWn by the procedures.
   For constraint cases we also check that the message names the
   expected constraint, so we know the RIGHT rule stopped the row.

   The procedure cases run outside the outer transaction of Part 4.
   When a procedure rolls back, it also rolls back the guard
   transaction (@@TRANCOUNT becomes 0); that is expected and harmless.

   Inside the SQL text, two single quotes ('') stand for one quote.
   ===================================================================== */
DECLARE @Cases TABLE
(
    Id             INT IDENTITY(1,1) PRIMARY KEY,
    Section        NVARCHAR(40)   NOT NULL,
    TestName       NVARCHAR(200)  NOT NULL,
    SqlText        NVARCHAR(MAX)  NOT NULL,
    ExpectedError  INT            NOT NULL,
    ExpectedText   NVARCHAR(128)  NULL   -- constraint name that must appear in the message
);

/* ---------- Part 2: CHECK constraints (error 547) ---------- */
INSERT INTO @Cases (Section, TestName, SqlText, ExpectedError, ExpectedText) VALUES
(N'CHECK', N'Accounts rejects a negative balance',
 N'INSERT INTO dbo.Accounts (AdminId, Name, AccountType, Balance) VALUES (@AdminId, N''Test negative'', N''Cash'', -1.00);',
 547, N'CK_Accounts_Balance'),
(N'CHECK', N'Accounts rejects an unknown account type',
 N'INSERT INTO dbo.Accounts (AdminId, Name, AccountType, Balance) VALUES (@AdminId, N''Test crypto'', N''Crypto'', 0);',
 547, N'CK_Accounts_AccountType'),
(N'CHECK', N'Categories rejects a type other than INCOME or EXPENSE',
 N'INSERT INTO dbo.Categories (Name, CategoryType) VALUES (N''Test category'', N''SAVINGS'');',
 547, N'CK_Categories_CategoryType'),
(N'CHECK', N'Transactions rejects an amount of 0',
 N'INSERT INTO dbo.Transactions (AccountId, CategoryId, AdminId, TransactionType, Amount) VALUES (@AccountId, @ExpenseCat, @AdminId, N''EXPENSE'', 0);',
 547, N'CK_Transactions_Amount'),
(N'CHECK', N'Transactions rejects a negative amount',
 N'INSERT INTO dbo.Transactions (AccountId, CategoryId, AdminId, TransactionType, Amount) VALUES (@AccountId, @ExpenseCat, @AdminId, N''EXPENSE'', -5.00);',
 547, N'CK_Transactions_Amount'),
(N'CHECK', N'Transactions rejects a type other than INCOME or EXPENSE',
 N'INSERT INTO dbo.Transactions (AccountId, CategoryId, AdminId, TransactionType, Amount) VALUES (@AccountId, @ExpenseCat, @AdminId, N''REFUND'', 10.00);',
 547, N'CK_Transactions_TransactionType'),
(N'CHECK', N'Transfers rejects the same account on both sides',
 N'INSERT INTO dbo.Transfers (FromAccountId, ToAccountId, AdminId, Amount) VALUES (@AccountId, @AccountId, @AdminId, 10.00);',
 547, N'CK_Transfers_DifferentAccounts'),
(N'CHECK', N'Transfers rejects an amount of 0',
 N'INSERT INTO dbo.Transfers (FromAccountId, ToAccountId, AdminId, Amount) VALUES (@AccountId, @OtherAccountId, @AdminId, 0);',
 547, N'CK_Transfers_Amount'),
(N'CHECK', N'Budgets rejects a limit of 0',
 N'INSERT INTO dbo.Budgets (CategoryId, AdminId, BudgetMonth, BudgetYear, LimitAmount) VALUES (@ExpenseCat, @AdminId, 1, 2031, 0);',
 547, N'CK_Budgets_LimitAmount'),
(N'CHECK', N'Budgets rejects month 13',
 N'INSERT INTO dbo.Budgets (CategoryId, AdminId, BudgetMonth, BudgetYear, LimitAmount) VALUES (@ExpenseCat, @AdminId, 13, 2031, 100.00);',
 547, N'CK_Budgets_BudgetMonth'),
(N'CHECK', N'Budgets rejects month 0',
 N'INSERT INTO dbo.Budgets (CategoryId, AdminId, BudgetMonth, BudgetYear, LimitAmount) VALUES (@ExpenseCat, @AdminId, 0, 2031, 100.00);',
 547, N'CK_Budgets_BudgetMonth'),
(N'CHECK', N'Budgets rejects year 2019',
 N'INSERT INTO dbo.Budgets (CategoryId, AdminId, BudgetMonth, BudgetYear, LimitAmount) VALUES (@ExpenseCat, @AdminId, 1, 2019, 100.00);',
 547, N'CK_Budgets_BudgetYear'),
(N'CHECK', N'Admins rejects an email without @ and a dot',
 N'INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N''Test'', N''not-an-email'', N''x'');',
 547, N'CK_Admins_Email');

/* ---------- Part 2: UNIQUE constraints (error 2627) ----------
   Each case inserts a row and then the same row again, so it does not
   depend on which rows the sample data has. The guard rollback removes
   the first row too. */
INSERT INTO @Cases (Section, TestName, SqlText, ExpectedError, ExpectedText) VALUES
(N'UNIQUE', N'Admins.Email must be unique',
 N'INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N''Test A'', N''dup.test@financetracker.test'', N''x'');
   INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N''Test B'', N''dup.test@financetracker.test'', N''x'');',
 2627, N'UQ_Admins_Email'),
(N'UNIQUE', N'Accounts (AdminId, Name) must be unique',
 N'INSERT INTO dbo.Accounts (AdminId, Name, AccountType) VALUES (@AdminId, N''Test duplicate'', N''Cash'');
   INSERT INTO dbo.Accounts (AdminId, Name, AccountType) VALUES (@AdminId, N''Test duplicate'', N''Bank'');',
 2627, N'UQ_Accounts_AdminId_Name'),
(N'UNIQUE', N'Categories (Name, CategoryType) must be unique',
 N'INSERT INTO dbo.Categories (Name, CategoryType) VALUES (N''Test duplicate'', N''EXPENSE'');
   INSERT INTO dbo.Categories (Name, CategoryType) VALUES (N''Test duplicate'', N''EXPENSE'');',
 2627, N'UQ_Categories_Name_CategoryType'),
(N'UNIQUE', N'Budgets (AdminId, CategoryId, BudgetMonth, BudgetYear) must be unique',
 N'INSERT INTO dbo.Budgets (CategoryId, AdminId, BudgetMonth, BudgetYear, LimitAmount) VALUES (@ExpenseCat, @AdminId, 2, 2031, 100.00);
   INSERT INTO dbo.Budgets (CategoryId, AdminId, BudgetMonth, BudgetYear, LimitAmount) VALUES (@ExpenseCat, @AdminId, 2, 2031, 200.00);',
 2627, N'UQ_Budgets_Admin_Cat_Month');

/* ---------- Part 2: FOREIGN KEY constraints (error 547) ---------- */
INSERT INTO @Cases (Section, TestName, SqlText, ExpectedError, ExpectedText) VALUES
(N'FOREIGN KEY', N'Accounts rejects an AdminId that does not exist',
 N'INSERT INTO dbo.Accounts (AdminId, Name, AccountType) VALUES (-1, N''Test orphan'', N''Cash'');',
 547, N'FK_Accounts_Admins'),
(N'FOREIGN KEY', N'Transactions rejects a CategoryId that does not exist',
 N'INSERT INTO dbo.Transactions (AccountId, CategoryId, AdminId, TransactionType, Amount) VALUES (@AccountId, -1, @AdminId, N''EXPENSE'', 10.00);',
 547, N'FK_Transactions_Categories'),
(N'FOREIGN KEY', N'Transfers rejects a destination account that does not exist',
 N'INSERT INTO dbo.Transfers (FromAccountId, ToAccountId, AdminId, Amount) VALUES (@AccountId, -1, @AdminId, 10.00);',
 547, N'FK_Transfers_Accounts_To'),
(N'FOREIGN KEY', N'Budgets rejects a CategoryId that does not exist',
 N'INSERT INTO dbo.Budgets (CategoryId, AdminId, BudgetMonth, BudgetYear, LimitAmount) VALUES (-1, @AdminId, 3, 2031, 100.00);',
 547, N'FK_Budgets_Categories');

/* ---------- Part 3: procedure business rules (50001-50013) ---------- */
INSERT INTO @Cases (Section, TestName, SqlText, ExpectedError, ExpectedText) VALUES
(N'sp_RecordTransaction', N'Amount 0 is rejected with 50005',
 N'EXEC dbo.sp_RecordTransaction @AdminId, @AccountId, @ExpenseCat, N''EXPENSE'', 0;',
 50005, NULL),
(N'sp_RecordTransaction', N'Income category on an expense is rejected with 50003',
 N'EXEC dbo.sp_RecordTransaction @AdminId, @AccountId, @IncomeCat, N''EXPENSE'', 1.00;',
 50003, NULL),
(N'sp_RecordTransaction', N'Expense category on an income is rejected with 50003',
 N'EXEC dbo.sp_RecordTransaction @AdminId, @AccountId, @ExpenseCat, N''INCOME'', 1.00;',
 50003, NULL),
(N'sp_RecordTransaction', N'Unknown category is rejected with 50002',
 N'EXEC dbo.sp_RecordTransaction @AdminId, @AccountId, -1, N''INCOME'', 1.00;',
 50002, NULL),
(N'sp_RecordTransaction', N'Unknown entry type is rejected with 50012',
 N'EXEC dbo.sp_RecordTransaction @AdminId, @AccountId, @IncomeCat, N''REFUND'', 1.00;',
 50012, NULL),
-- Setup and the failing call run in the same guard transaction. The
-- procedure's ROLLBACK undoes the setup as well, which is what we want.
(N'sp_RecordTransaction', N'Another admin''s account is rejected with 50001',
 N'DECLARE @Ids TABLE (Id INT);
   INSERT INTO @Ids EXEC dbo.sp_RegisterAdmin N''Other Admin'', N''other.admin@financetracker.test'', N''test-hash'';
   DECLARE @OtherAdmin INT = (SELECT MAX(Id) FROM @Ids);
   DELETE FROM @Ids;
   INSERT INTO @Ids EXEC dbo.sp_AddAccount @OtherAdmin, N''Other cash'', N''Cash'', 100.00;
   DECLARE @OtherAccount INT = (SELECT MAX(Id) FROM @Ids);
   EXEC dbo.sp_RecordTransaction @AdminId, @OtherAccount, @IncomeCat, N''INCOME'', 10.00;',
 50001, NULL),
(N'sp_RecordTransaction', N'Archived account is rejected with 50001',
 N'DECLARE @Ids TABLE (Id INT);
   INSERT INTO @Ids EXEC dbo.sp_AddAccount @AdminId, N''Test archived'', N''Cash'', 0;
   DECLARE @Archived INT = (SELECT MAX(Id) FROM @Ids);
   EXEC dbo.sp_ArchiveAccount @AdminId, @Archived;
   EXEC dbo.sp_RecordTransaction @AdminId, @Archived, @IncomeCat, N''INCOME'', 10.00;',
 50001, NULL),
(N'sp_TransferFunds', N'Same source and destination is rejected with 50006',
 N'EXEC dbo.sp_TransferFunds @AdminId, @AccountId, @AccountId, 10.00;',
 50006, NULL),
(N'sp_TransferFunds', N'Amount 0 is rejected with 50005',
 N'EXEC dbo.sp_TransferFunds @AdminId, @AccountId, @OtherAccountId, 0;',
 50005, NULL),
(N'sp_TransferFunds', N'Unknown destination account is rejected with 50001',
 N'EXEC dbo.sp_TransferFunds @AdminId, @FundedAccountId, -1, 1.00;',
 50001, NULL),
(N'sp_SetMonthlyBudget', N'Income category is rejected with 50007',
 N'EXEC dbo.sp_SetMonthlyBudget @AdminId, @IncomeCat, 1, 2031, 100.00;',
 50007, NULL),
(N'sp_SetMonthlyBudget', N'Month 13 is rejected with 50008',
 N'EXEC dbo.sp_SetMonthlyBudget @AdminId, @ExpenseCat, 13, 2031, 100.00;',
 50008, NULL),
(N'sp_SetMonthlyBudget', N'Year 2019 is rejected with 50008',
 N'EXEC dbo.sp_SetMonthlyBudget @AdminId, @ExpenseCat, 1, 2019, 100.00;',
 50008, NULL),
(N'sp_SetMonthlyBudget', N'Limit 0 is rejected with 50005',
 N'EXEC dbo.sp_SetMonthlyBudget @AdminId, @ExpenseCat, 1, 2031, 0;',
 50005, NULL),
(N'sp_ArchiveAccount', N'Account that still has money is rejected with 50013',
 N'EXEC dbo.sp_ArchiveAccount @AdminId, @FundedAccountId;',
 50013, NULL),
(N'sp_ArchiveAccount', N'Unknown account is rejected with 50001',
 N'EXEC dbo.sp_ArchiveAccount @AdminId, -1;',
 50001, NULL),
(N'sp_AddAccount', N'Duplicate account name is rejected with 50009',
 N'DECLARE @Name NVARCHAR(100) = (SELECT Name FROM dbo.Accounts WHERE Id = @AccountId);
   EXEC dbo.sp_AddAccount @AdminId, @Name, N''Cash'', 0;',
 50009, NULL),
(N'sp_AddAccount', N'Unknown account type is rejected with 50010',
 N'EXEC dbo.sp_AddAccount @AdminId, N''Test crypto'', N''Crypto'', 0;',
 50010, NULL),
(N'sp_AddAccount', N'Negative opening balance is rejected with 50005',
 N'EXEC dbo.sp_AddAccount @AdminId, N''Test negative'', N''Cash'', -1.00;',
 50005, NULL),
(N'sp_UpdateAccount', N'Unknown account is rejected with 50001',
 N'EXEC dbo.sp_UpdateAccount @AdminId, -1, N''Test name'', N''Cash'';',
 50001, NULL),
-- The email is sent in upper case with spaces around it. The procedure
-- trims and lower-cases it first, so it still counts as a duplicate.
(N'sp_RegisterAdmin', N'Email already registered (any case, extra spaces) is rejected with 50011',
 N'DECLARE @Email NVARCHAR(150) = N''  '' + (SELECT UPPER(Email) FROM dbo.Admins WHERE Id = @AdminId) + N'' '';
   EXEC dbo.sp_RegisterAdmin N''Copy Admin'', @Email, N''test-hash'';',
 50011, NULL),
(N'sp_AddCategory', N'Unknown category type is rejected with 50012',
 N'EXEC dbo.sp_AddCategory N''Test category'', N''SAVINGS'';',
 50012, NULL),
(N'sp_AddCategory', N'Duplicate category name and type is rejected with 50009',
 N'DECLARE @Name NVARCHAR(50) = (SELECT Name FROM dbo.Categories WHERE Id = @ExpenseCat);
   EXEC dbo.sp_AddCategory @Name, N''EXPENSE'';',
 50009, NULL),
(N'sp_UpdateCategory', N'Unknown category is rejected with 50002',
 N'EXEC dbo.sp_UpdateCategory -1, N''Test name'';',
 50002, NULL),
(N'sp_DeleteBudget', N'Unknown budget is rejected with 50002',
 N'EXEC dbo.sp_DeleteBudget @AdminId, -1;',
 50002, NULL);

RAISERROR(N'Parts 2 and 3: constraint and business rule checks', 0, 1) WITH NOWAIT;

-- Parameters every case may use (a case can ignore the ones it does not need)
DECLARE @Params NVARCHAR(400) =
    N'@AdminId INT, @AccountId INT, @OtherAccountId INT, @FundedAccountId INT, @IncomeCat INT, @ExpenseCat INT';
DECLARE @CaseId INT = 1;
DECLARE @CaseCount INT = (SELECT MAX(Id) FROM @Cases);
DECLARE @CaseSection NVARCHAR(40), @CaseName NVARCHAR(200), @CaseSql NVARCHAR(MAX);
DECLARE @CaseExpected INT, @CaseText NVARCHAR(128);

WHILE @CaseId <= @CaseCount
BEGIN
    SELECT @CaseSection  = Section,
           @CaseName     = TestName,
           @CaseSql      = SqlText,
           @CaseExpected = ExpectedError,
           @CaseText     = ExpectedText
    FROM @Cases
    WHERE Id = @CaseId;

    SELECT @Err = NULL, @ErrMsg = NULL;

    BEGIN TRANSACTION;   -- guard: always rolled back below
    BEGIN TRY
        EXEC sys.sp_executesql @CaseSql, @Params,
             @AdminId         = @DemoAdmin,
             @AccountId       = @AccountId,
             @OtherAccountId  = @OtherAccountId,
             @FundedAccountId = @FundedAccountId,
             @IncomeCat       = @IncomeCat,
             @ExpenseCat      = @ExpenseCat;
    END TRY
    BEGIN CATCH
        SELECT @Err = ERROR_NUMBER(), @ErrMsg = ERROR_MESSAGE();
    END CATCH;

    -- The procedure may already have rolled back (then @@TRANCOUNT = 0).
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (@CaseSection, @CaseName,
            CASE WHEN @Err = @CaseExpected
                      AND (@CaseText IS NULL OR @ErrMsg LIKE N'%' + @CaseText + N'%')
                 THEN 1 ELSE 0 END,
            CONCAT(N'Expected error ', @CaseExpected,
                   CASE WHEN @CaseText IS NULL THEN N'' ELSE N' (' + @CaseText + N')' END,
                   N', got ', ISNULL(CAST(@Err AS NVARCHAR(12)), N'no error'),
                   CASE WHEN @ErrMsg IS NULL THEN N'' ELSE N': ' + @ErrMsg END));

    SET @CaseId += 1;
END

/* ---------------------------------------------------------------------
   Part 3 (continued): failures that must also leave balances unchanged.
   We read the data AFTER the failed call but BEFORE the guard rollback.
   If the procedure wrongly saved the row, we would see it here.
   --------------------------------------------------------------------- */

-- 3.a Expense larger than the balance -> 50004, balance unchanged
SET @Bal = (SELECT Balance FROM dbo.Accounts WHERE Id = @AccountId);
SET @Cnt = (SELECT COUNT(*) FROM dbo.Transactions);
SELECT @Err = NULL, @ErrMsg = NULL;

BEGIN TRANSACTION;   -- guard
BEGIN TRY
    SET @Amt = @Bal + 1.00;
    EXEC dbo.sp_RecordTransaction @DemoAdmin, @AccountId, @ExpenseCat, N'EXPENSE', @Amt;
END TRY
BEGIN CATCH
    SELECT @Err = ERROR_NUMBER(), @ErrMsg = ERROR_MESSAGE();
END CATCH;
SET @Bal2 = (SELECT Balance FROM dbo.Accounts WHERE Id = @AccountId);
SET @Cnt2 = (SELECT COUNT(*) FROM dbo.Transactions);
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'sp_RecordTransaction', N'Expense over the balance is rejected with 50004',
        CASE WHEN @Err = 50004 THEN 1 ELSE 0 END,
        CONCAT(N'Got ', ISNULL(CAST(@Err AS NVARCHAR(12)), N'no error'), N': ', @ErrMsg)),
       (N'sp_RecordTransaction', N'Rejected expense leaves the balance and entries unchanged',
        CASE WHEN @Bal2 = @Bal AND @Cnt2 = @Cnt THEN 1 ELSE 0 END,
        CONCAT(N'Balance ', @Bal, N' -> ', @Bal2, N', entries ', @Cnt, N' -> ', @Cnt2));

-- 3.b Transfer larger than the source balance -> 50004, nothing changed
SET @Bal  = (SELECT Balance FROM dbo.Accounts WHERE Id = @AccountId);
SET @Sum  = (SELECT Balance FROM dbo.Accounts WHERE Id = @OtherAccountId);
SET @Cnt  = (SELECT COUNT(*) FROM dbo.Transfers);
SELECT @Err = NULL, @ErrMsg = NULL;

BEGIN TRANSACTION;   -- guard
BEGIN TRY
    SET @Amt = @Bal + 1.00;
    EXEC dbo.sp_TransferFunds @DemoAdmin, @AccountId, @OtherAccountId, @Amt;
END TRY
BEGIN CATCH
    SELECT @Err = ERROR_NUMBER(), @ErrMsg = ERROR_MESSAGE();
END CATCH;
SET @Bal2 = (SELECT Balance FROM dbo.Accounts WHERE Id = @AccountId);
SET @Sum2 = (SELECT Balance FROM dbo.Accounts WHERE Id = @OtherAccountId);
SET @Cnt2 = (SELECT COUNT(*) FROM dbo.Transfers);
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'sp_TransferFunds', N'Transfer over the source balance is rejected with 50004',
        CASE WHEN @Err = 50004 THEN 1 ELSE 0 END,
        CONCAT(N'Got ', ISNULL(CAST(@Err AS NVARCHAR(12)), N'no error'), N': ', @ErrMsg)),
       (N'sp_TransferFunds', N'Rejected transfer leaves both balances and the transfer list unchanged',
        CASE WHEN @Bal2 = @Bal AND @Sum2 = @Sum AND @Cnt2 = @Cnt THEN 1 ELSE 0 END,
        CONCAT(N'From ', @Bal, N' -> ', @Bal2, N', to ', @Sum, N' -> ', @Sum2, N', transfers ', @Cnt, N' -> ', @Cnt2));

-- 3.c The failed calls above changed nothing at all
SET @SnapNow = CONCAT(
    (SELECT COUNT(*) FROM dbo.Admins), N'|',
    (SELECT COUNT(*) FROM dbo.Accounts), N'|',
    (SELECT COUNT(*) FROM dbo.Categories), N'|',
    (SELECT COUNT(*) FROM dbo.Transactions), N'|',
    (SELECT COUNT(*) FROM dbo.Transfers), N'|',
    (SELECT COUNT(*) FROM dbo.Budgets), N'|',
    (SELECT SUM(Balance) FROM dbo.Accounts), N'|',
    (SELECT CHECKSUM_AGG(CHECKSUM(Id, Balance, IsActive, Name, AccountType)) FROM dbo.Accounts), N'|',
    (SELECT CHECKSUM_AGG(CHECKSUM(Id, LimitAmount)) FROM dbo.Budgets));
INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Rollback', N'Rejected rows and failed procedure calls left no data behind',
        CASE WHEN @SnapNow = @SnapStart THEN 1 ELSE 0 END,
        CONCAT(N'Before ', @SnapStart, N', after ', @SnapNow));


/* =====================================================================
   PART 4 - Procedure calls that must succeed
   ---------------------------------------------------------------------
   Everything here runs inside ONE outer transaction that is rolled
   back at the end. Procedures that BEGIN and COMMIT inside it only
   lower @@TRANCOUNT from 2 to 1, so our final ROLLBACK still undoes
   their work.

   A temporary admin with its own accounts is created first, so the
   expected numbers do not depend on the sample data.

   If anything here fails unexpectedly, the CATCH block records it and
   the rest of Part 4 is skipped. Nothing is left behind: either the
   procedure already rolled back, or our ROLLBACK does it.
   ===================================================================== */
RAISERROR(N'Part 4: successful procedure calls (rolled back at the end)', 0, 1) WITH NOWAIT;

DECLARE @TmpAdmin   INT;
DECLARE @TWallet    INT;   -- Cash,     opening 1000
DECLARE @TBank      INT;   -- Bank,     opening 500
DECLARE @TEmpty     INT;   -- E-Wallet, opening 0, archived later
DECLARE @TDefaults  INT;   -- inserted directly to test DEFAULT values
DECLARE @TxId       INT;
DECLARE @TrId       INT;
DECLARE @B1         INT;
DECLARE @B2         INT;
DECLARE @Ret        DECIMAL(18,2);
DECLARE @Inc1 DECIMAL(18,2), @Exp1 DECIMAL(18,2), @Tot1 DECIMAL(18,2);
DECLARE @Inc2 DECIMAL(18,2), @Exp2 DECIMAL(18,2), @Tot2 DECIMAL(18,2);
DECLARE @Status     NVARCHAR(20);
DECLARE @Spent      DECIMAL(18,2);
DECLARE @Pct        DECIMAL(9,2);
DECLARE @Dt         DATE;
DECLARE @Created    DATETIME;
DECLARE @Active     BIT;

BEGIN TRANSACTION;   -- outer transaction for all write tests
BEGIN TRY

    /* ---------- 4.1 sp_RegisterAdmin creates the temporary admin ---------- */
    DELETE FROM @Ids;
    INSERT INTO @Ids EXEC dbo.sp_RegisterAdmin N'  Test Admin ', N'  Test.Admin@FinanceTracker.Test ', N'test-hash';
    SET @TmpAdmin = (SELECT MAX(Id) FROM @Ids);

    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_RegisterAdmin', N'New admin is saved with a trimmed, lower-case email',
            CASE WHEN EXISTS (SELECT 1 FROM dbo.Admins
                              WHERE Id = @TmpAdmin
                                AND Email = N'test.admin@financetracker.test'
                                AND FullName = N'Test Admin') THEN 1 ELSE 0 END,
            CONCAT(N'AdminId ', @TmpAdmin));

    -- DEFAULT: Admins.CreatedAt
    SET @Created = (SELECT CreatedAt FROM dbo.Admins WHERE Id = @TmpAdmin);
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'DEFAULT', N'Admins.CreatedAt is filled with the current time',
            CASE WHEN @Created >= DATEADD(MINUTE, -5, GETDATE()) AND @Created <= DATEADD(MINUTE, 1, GETDATE()) THEN 1 ELSE 0 END,
            CONCAT(N'CreatedAt ', CONVERT(NVARCHAR(30), @Created, 121)));

    -- sp_GetAdminForLogin finds the admin with any case and spaces
    SET @Cnt = 0;
    CREATE TABLE #Login (AdminId INT, FullName NVARCHAR(100), Email NVARCHAR(150), PasswordHash NVARCHAR(256));
    INSERT INTO #Login EXEC dbo.sp_GetAdminForLogin N' TEST.ADMIN@financetracker.test ';
    SET @Cnt = (SELECT COUNT(*) FROM #Login WHERE AdminId = @TmpAdmin AND PasswordHash = N'test-hash');
    DROP TABLE #Login;
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_GetAdminForLogin', N'Finds the admin by email, ignoring case and spaces',
            CASE WHEN @Cnt = 1 THEN 1 ELSE 0 END, CONCAT(@Cnt, N' row(s)'));

    /* ---------- 4.2 sp_AddAccount ---------- */
    DELETE FROM @Ids;
    INSERT INTO @Ids EXEC dbo.sp_AddAccount @TmpAdmin, N'Test Wallet', N'Cash', 1000.00;
    SET @TWallet = (SELECT MAX(Id) FROM @Ids);
    DELETE FROM @Ids;
    INSERT INTO @Ids EXEC dbo.sp_AddAccount @TmpAdmin, N'Test Bank', N'Bank', 500.00;
    SET @TBank = (SELECT MAX(Id) FROM @Ids);
    DELETE FROM @Ids;
    INSERT INTO @Ids EXEC dbo.sp_AddAccount @TmpAdmin, N'Test Empty', N'E-Wallet';   -- opening balance uses the default 0
    SET @TEmpty = (SELECT MAX(Id) FROM @Ids);

    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_AddAccount', N'New accounts start active with their opening balance',
            CASE WHEN (SELECT Balance FROM dbo.Accounts WHERE Id = @TWallet AND IsActive = 1) = 1000.00
                  AND (SELECT Balance FROM dbo.Accounts WHERE Id = @TBank   AND IsActive = 1) = 500.00
                  AND (SELECT Balance FROM dbo.Accounts WHERE Id = @TEmpty  AND IsActive = 1) = 0
                 THEN 1 ELSE 0 END,
            CONCAT(N'Ids ', @TWallet, N', ', @TBank, N', ', @TEmpty));

    -- sp_UpdateAccount renames and changes the type, balance stays
    EXEC dbo.sp_UpdateAccount @TmpAdmin, @TBank, N'Test Bank Renamed', N'Savings';
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_UpdateAccount', N'Rename and type change keep the balance',
            CASE WHEN EXISTS (SELECT 1 FROM dbo.Accounts
                              WHERE Id = @TBank AND Name = N'Test Bank Renamed'
                                AND AccountType = N'Savings' AND Balance = 500.00) THEN 1 ELSE 0 END,
            NULL);

    /* ---------- 4.3 DEFAULT values on direct inserts ----------
       These rows skip the procedures on purpose, only to show what SQL
       Server fills in by itself. They do not change any balance. */
    INSERT INTO dbo.Accounts (AdminId, Name, AccountType)
    VALUES (@TmpAdmin, N'Test Defaults', N'Savings');
    SET @TDefaults = CAST(SCOPE_IDENTITY() AS INT);

    SELECT @Bal = Balance, @Active = IsActive, @Created = CreatedAt
    FROM dbo.Accounts WHERE Id = @TDefaults;
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'DEFAULT', N'Accounts fills Balance = 0, IsActive = 1 and CreatedAt',
            CASE WHEN @Bal = 0 AND @Active = 1 AND @Created >= DATEADD(MINUTE, -5, GETDATE()) THEN 1 ELSE 0 END,
            CONCAT(N'Balance ', @Bal, N', IsActive ', CAST(@Active AS INT), N', CreatedAt ', CONVERT(NVARCHAR(30), @Created, 121)));

    INSERT INTO dbo.Transactions (AccountId, CategoryId, AdminId, TransactionType, Amount)
    VALUES (@TDefaults, @IncomeCat, @TmpAdmin, N'INCOME', 1.00);
    SET @TxId = CAST(SCOPE_IDENTITY() AS INT);

    SELECT @Dt = TransactionDate, @Created = CreatedAt FROM dbo.Transactions WHERE Id = @TxId;
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'DEFAULT', N'Transactions fills TransactionDate = today and CreatedAt',
            CASE WHEN @Dt = CAST(GETDATE() AS DATE) AND @Created IS NOT NULL THEN 1 ELSE 0 END,
            CONCAT(N'TransactionDate ', @Dt));

    INSERT INTO dbo.Transfers (FromAccountId, ToAccountId, AdminId, Amount)
    VALUES (@TDefaults, @TEmpty, @TmpAdmin, 1.00);
    SET @TrId = CAST(SCOPE_IDENTITY() AS INT);

    SELECT @Dt = TransferDate, @Created = CreatedAt FROM dbo.Transfers WHERE Id = @TrId;
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'DEFAULT', N'Transfers fills TransferDate = today and CreatedAt',
            CASE WHEN @Dt = CAST(GETDATE() AS DATE) AND @Created IS NOT NULL THEN 1 ELSE 0 END,
            CONCAT(N'TransferDate ', @Dt));

    /* ---------- 4.4 sp_RecordTransaction ---------- */
    -- Income: 1000 + 250 = 1250 (no date given, so today is used)
    DELETE FROM @Rec;
    INSERT INTO @Rec EXEC dbo.sp_RecordTransaction @TmpAdmin, @TWallet, @IncomeCat, N'INCOME', 250.00, NULL, N'Test income';
    SELECT @TxId = TransactionId, @Ret = NewBalance FROM @Rec;
    SET @Bal = (SELECT Balance FROM dbo.Accounts WHERE Id = @TWallet);
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_RecordTransaction', N'Income of 250 raises the balance from 1000 to 1250',
            CASE WHEN @Bal = 1250.00 AND @Ret = 1250.00 THEN 1 ELSE 0 END,
            CONCAT(N'Balance ', @Bal, N', returned NewBalance ', @Ret));

    -- Expense: 1250 - 200 = 1050
    DELETE FROM @Rec;
    INSERT INTO @Rec EXEC dbo.sp_RecordTransaction @TmpAdmin, @TWallet, @ExpenseCat, N'EXPENSE', 200.00, @Today, N'Test expense';
    SELECT @TxId = TransactionId, @Ret = NewBalance FROM @Rec;
    SET @Bal = (SELECT Balance FROM dbo.Accounts WHERE Id = @TWallet);
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_RecordTransaction', N'Expense of 200 lowers the balance from 1250 to 1050',
            CASE WHEN @Bal = 1050.00 AND @Ret = 1050.00 THEN 1 ELSE 0 END,
            CONCAT(N'Balance ', @Bal, N', returned NewBalance ', @Ret));

    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_RecordTransaction', N'The expense appears in vw_TransactionDetails with SignedAmount -200',
            CASE WHEN EXISTS (SELECT 1 FROM dbo.vw_TransactionDetails
                              WHERE TransactionId = @TxId AND SignedAmount = -200.00
                                AND AccountName = N'Test Wallet' AND Notes = N'Test expense') THEN 1 ELSE 0 END,
            CONCAT(N'TransactionId ', @TxId));

    -- An expense of exactly the whole balance is allowed (balance becomes 0)
    DELETE FROM @Rec;
    INSERT INTO @Rec EXEC dbo.sp_RecordTransaction @TmpAdmin, @TBank, @ExpenseCat, N'EXPENSE', 500.00, @Today, NULL;
    SET @Bal = (SELECT Balance FROM dbo.Accounts WHERE Id = @TBank);
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_RecordTransaction', N'Expense equal to the whole balance is allowed and leaves 0',
            CASE WHEN @Bal = 0 THEN 1 ELSE 0 END, CONCAT(N'Balance ', @Bal));

    -- Put the bank back to 500 with an income so the transfer test is simple
    DELETE FROM @Rec;
    INSERT INTO @Rec EXEC dbo.sp_RecordTransaction @TmpAdmin, @TBank, @IncomeCat, N'INCOME', 500.00, @Today, NULL;

    /* ---------- 4.5 sp_TransferFunds ---------- */
    -- Dashboard numbers before the transfer
    DELETE FROM @Dash;
    INSERT INTO @Dash EXEC dbo.sp_GetDashboardSummary @AdminId = @TmpAdmin;
    SELECT @Inc1 = MonthlyIncome, @Exp1 = MonthlyExpenses, @Tot1 = TotalBalance FROM @Dash;
    SET @Sum = (SELECT SUM(Balance) FROM dbo.Accounts WHERE AdminId = @TmpAdmin);

    -- Move 300 from the wallet (1050) to the bank (500)
    DELETE FROM @Ids;
    INSERT INTO @Ids EXEC dbo.sp_TransferFunds @TmpAdmin, @TWallet, @TBank, 300.00, NULL, N'Test transfer';
    SET @TrId = (SELECT MAX(Id) FROM @Ids);

    SET @Bal  = (SELECT Balance FROM dbo.Accounts WHERE Id = @TWallet);
    SET @Bal2 = (SELECT Balance FROM dbo.Accounts WHERE Id = @TBank);
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_TransferFunds', N'Transfer of 300 moves money on both sides (1050 -> 750, 500 -> 800)',
            CASE WHEN @Bal = 750.00 AND @Bal2 = 800.00 THEN 1 ELSE 0 END,
            CONCAT(N'From ', @Bal, N', to ', @Bal2));

    SET @Sum2 = (SELECT SUM(Balance) FROM dbo.Accounts WHERE AdminId = @TmpAdmin);
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_TransferFunds', N'Transfer keeps the admin''s total balance the same',
            CASE WHEN @Sum2 = @Sum THEN 1 ELSE 0 END, CONCAT(N'Before ', @Sum, N', after ', @Sum2));

    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_TransferFunds', N'Transfer appears in vw_TransferHistory with both account names',
            CASE WHEN EXISTS (SELECT 1 FROM dbo.vw_TransferHistory
                              WHERE TransferId = @TrId AND Amount = 300.00
                                AND FromAccountName = N'Test Wallet' AND ToAccountName = N'Test Bank Renamed'
                                AND TransferDate = CAST(GETDATE() AS DATE)) THEN 1 ELSE 0 END,
            CONCAT(N'TransferId ', @TrId));

    -- Dashboard numbers after the transfer: income and expenses must not move
    DELETE FROM @Dash;
    INSERT INTO @Dash EXEC dbo.sp_GetDashboardSummary @AdminId = @TmpAdmin;
    SELECT @Inc2 = MonthlyIncome, @Exp2 = MonthlyExpenses, @Tot2 = TotalBalance FROM @Dash;
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_TransferFunds', N'Transfer does not change dashboard income, expenses or total balance',
            CASE WHEN @Inc2 = @Inc1 AND @Exp2 = @Exp1 AND @Tot2 = @Tot1 THEN 1 ELSE 0 END,
            CONCAT(N'Income ', @Inc1, N' -> ', @Inc2, N', expenses ', @Exp1, N' -> ', @Exp2, N', total ', @Tot1, N' -> ', @Tot2));

    -- Dashboard income: 1 (default test) + 250 + 500 = 751; expenses: 200 + 500 = 700
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_GetDashboardSummary', N'Monthly income 751 and expenses 700 for the test admin',
            CASE WHEN @Inc2 = 751.00 AND @Exp2 = 700.00 THEN 1 ELSE 0 END,
            CONCAT(N'Income ', @Inc2, N', expenses ', @Exp2));

    /* ---------- 4.6 sp_SetMonthlyBudget and vw_MonthlyBudgetStatus ----------
       The test admin spent 200 + 500 = 700 in @ExpenseCat this month. */
    DELETE FROM @Ids;
    INSERT INTO @Ids EXEC dbo.sp_SetMonthlyBudget @TmpAdmin, @ExpenseCat, @M, @Y, 2000.00;
    SET @B1 = (SELECT MAX(Id) FROM @Ids);
    SET @Cnt = (SELECT COUNT(*) FROM dbo.Budgets
                WHERE AdminId = @TmpAdmin AND CategoryId = @ExpenseCat AND BudgetMonth = @M AND BudgetYear = @Y);
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_SetMonthlyBudget', N'First call inserts one budget row',
            CASE WHEN @Cnt = 1 AND @B1 IS NOT NULL THEN 1 ELSE 0 END, CONCAT(@Cnt, N' row(s), BudgetId ', @B1));

    SET @Created = (SELECT CreatedAt FROM dbo.Budgets WHERE Id = @B1);
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'DEFAULT', N'Budgets.CreatedAt is filled', CASE WHEN @Created IS NOT NULL THEN 1 ELSE 0 END, NULL);

    -- 700 of 2000 = 35% -> On Track
    SELECT @Status = NULL, @Spent = NULL, @Pct = NULL;
    SELECT @Status = BudgetStatus, @Spent = SpentAmount, @Pct = PercentUsed
    FROM dbo.vw_MonthlyBudgetStatus WHERE BudgetId = @B1;
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'vw_MonthlyBudgetStatus', N'700 of 2000 (35%) is On Track',
            CASE WHEN @Status = N'On Track' AND @Spent = 700.00 AND @Pct = 35.00 THEN 1 ELSE 0 END,
            CONCAT(@Status, N', spent ', @Spent, N', ', @Pct, N'%'));

    -- Second call for the same month updates the same row
    DELETE FROM @Ids;
    INSERT INTO @Ids EXEC dbo.sp_SetMonthlyBudget @TmpAdmin, @ExpenseCat, @M, @Y, 875.00;
    SET @B2 = (SELECT MAX(Id) FROM @Ids);
    SET @Cnt = (SELECT COUNT(*) FROM dbo.Budgets
                WHERE AdminId = @TmpAdmin AND CategoryId = @ExpenseCat AND BudgetMonth = @M AND BudgetYear = @Y);
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_SetMonthlyBudget', N'Second call updates the same row (count stays 1)',
            CASE WHEN @Cnt = 1 AND @B2 = @B1
                      AND (SELECT LimitAmount FROM dbo.Budgets WHERE Id = @B1) = 875.00 THEN 1 ELSE 0 END,
            CONCAT(@Cnt, N' row(s), first Id ', @B1, N', second Id ', @B2));

    -- 700 of 875 = exactly 80% -> Near Limit
    SELECT @Status = NULL, @Spent = NULL, @Pct = NULL;
    SELECT @Status = BudgetStatus, @Spent = SpentAmount, @Pct = PercentUsed
    FROM dbo.vw_MonthlyBudgetStatus WHERE BudgetId = @B1;
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'vw_MonthlyBudgetStatus', N'700 of 875 (exactly 80%) is Near Limit',
            CASE WHEN @Status = N'Near Limit' AND @Pct = 80.00 THEN 1 ELSE 0 END,
            CONCAT(@Status, N', ', @Pct, N'%'));

    -- 700 of 875.01 is just under 80% -> On Track
    DELETE FROM @Ids;
    INSERT INTO @Ids EXEC dbo.sp_SetMonthlyBudget @TmpAdmin, @ExpenseCat, @M, @Y, 875.01;
    SELECT @Status = NULL;
    SELECT @Status = BudgetStatus FROM dbo.vw_MonthlyBudgetStatus WHERE BudgetId = @B1;
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'vw_MonthlyBudgetStatus', N'700 of 875.01 (just under 80%) is On Track',
            CASE WHEN @Status = N'On Track' THEN 1 ELSE 0 END, @Status);

    -- 700 of 700 = exactly 100% -> Over Limit
    DELETE FROM @Ids;
    INSERT INTO @Ids EXEC dbo.sp_SetMonthlyBudget @TmpAdmin, @ExpenseCat, @M, @Y, 700.00;
    SELECT @Status = NULL, @Pct = NULL;
    SELECT @Status = BudgetStatus, @Pct = PercentUsed, @Bal = RemainingAmount
    FROM dbo.vw_MonthlyBudgetStatus WHERE BudgetId = @B1;
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'vw_MonthlyBudgetStatus', N'700 of 700 (exactly 100%) is Over Limit with 0 remaining',
            CASE WHEN @Status = N'Over Limit' AND @Pct = 100.00 AND @Bal = 0 THEN 1 ELSE 0 END,
            CONCAT(@Status, N', ', @Pct, N'%, remaining ', @Bal));

    -- 700 of 500 = 140% -> Over Limit with a negative remaining amount
    DELETE FROM @Ids;
    INSERT INTO @Ids EXEC dbo.sp_SetMonthlyBudget @TmpAdmin, @ExpenseCat, @M, @Y, 500.00;
    SELECT @Status = NULL, @Pct = NULL;
    SELECT @Status = BudgetStatus, @Pct = PercentUsed, @Bal = RemainingAmount
    FROM dbo.vw_MonthlyBudgetStatus WHERE BudgetId = @B1;
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'vw_MonthlyBudgetStatus', N'700 of 500 (140%) is Over Limit with -200 remaining',
            CASE WHEN @Status = N'Over Limit' AND @Pct = 140.00 AND @Bal = -200.00 THEN 1 ELSE 0 END,
            CONCAT(@Status, N', ', @Pct, N'%, remaining ', @Bal));

    -- The dashboard counts this budget as over the limit
    DELETE FROM @Dash;
    INSERT INTO @Dash EXEC dbo.sp_GetDashboardSummary @AdminId = @TmpAdmin;
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    SELECT N'sp_GetDashboardSummary', N'Over-limit budget is counted on the dashboard',
           CASE WHEN BudgetsOverLimit = 1 AND BudgetsNearLimit = 0 THEN 1 ELSE 0 END,
           CONCAT(N'Near ', BudgetsNearLimit, N', over ', BudgetsOverLimit)
    FROM @Dash;

    -- sp_DeleteBudget removes it
    EXEC dbo.sp_DeleteBudget @TmpAdmin, @B1;
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_DeleteBudget', N'Budget is deleted',
            CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.Budgets WHERE Id = @B1) THEN 1 ELSE 0 END, NULL);

    /* ---------- 4.7 sp_ArchiveAccount ----------
       Give the empty account some history that nets to 0, then archive it.
       (It also received 1.00 from the direct-insert DEFAULT test above
       without a balance update, so its Balance is still 0.) */
    DELETE FROM @Rec;
    INSERT INTO @Rec EXEC dbo.sp_RecordTransaction @TmpAdmin, @TEmpty, @IncomeCat,  N'INCOME',  100.00, @Today, N'Test in';
    DELETE FROM @Rec;
    INSERT INTO @Rec EXEC dbo.sp_RecordTransaction @TmpAdmin, @TEmpty, @ExpenseCat, N'EXPENSE', 100.00, @Today, N'Test out';

    EXEC dbo.sp_ArchiveAccount @TmpAdmin, @TEmpty;

    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_ArchiveAccount', N'Zero-balance account is archived (IsActive = 0)',
            CASE WHEN (SELECT IsActive FROM dbo.Accounts WHERE Id = @TEmpty) = 0 THEN 1 ELSE 0 END, NULL),
           (N'sp_ArchiveAccount', N'Archived account disappears from vw_AccountSummary',
            CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.vw_AccountSummary WHERE AccountId = @TEmpty) THEN 1 ELSE 0 END, NULL);

    SET @Cnt = (SELECT COUNT(*) FROM dbo.vw_TransactionDetails WHERE AccountId = @TEmpty AND AccountIsActive = 0);
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_ArchiveAccount', N'Archived account''s entries stay in vw_TransactionDetails',
            CASE WHEN @Cnt = 2 THEN 1 ELSE 0 END, CONCAT(@Cnt, N' entr(ies) found'));

    -- The dashboard no longer counts the archived account
    DELETE FROM @Dash;
    INSERT INTO @Dash EXEC dbo.sp_GetDashboardSummary @AdminId = @TmpAdmin;
    SET @Sum = (SELECT SUM(Balance) FROM dbo.Accounts WHERE AdminId = @TmpAdmin AND IsActive = 1);
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    SELECT N'sp_GetDashboardSummary', N'Archived account is left out of ActiveAccounts and TotalBalance',
           CASE WHEN ActiveAccounts = 3 AND TotalBalance = @Sum THEN 1 ELSE 0 END,
           CONCAT(N'ActiveAccounts ', ActiveAccounts, N', TotalBalance ', TotalBalance, N', expected ', @Sum)
    FROM @Dash;

    /* ---------- 4.8 sp_AddCategory and sp_UpdateCategory ---------- */
    DELETE FROM @Ids;
    INSERT INTO @Ids EXEC dbo.sp_AddCategory N' Test Category ', N' expense ', N'  ';
    SET @TxId = (SELECT MAX(Id) FROM @Ids);
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_AddCategory', N'New category is trimmed, type upper-cased, blank description saved as NULL',
            CASE WHEN EXISTS (SELECT 1 FROM dbo.Categories
                              WHERE Id = @TxId AND Name = N'Test Category'
                                AND CategoryType = N'EXPENSE' AND Description IS NULL) THEN 1 ELSE 0 END,
            CONCAT(N'CategoryId ', @TxId));

    EXEC dbo.sp_UpdateCategory @TxId, N'Test Category Renamed', N'Changed by tests';
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'sp_UpdateCategory', N'Category name and description are updated, type stays',
            CASE WHEN EXISTS (SELECT 1 FROM dbo.Categories
                              WHERE Id = @TxId AND Name = N'Test Category Renamed'
                                AND CategoryType = N'EXPENSE' AND Description = N'Changed by tests') THEN 1 ELSE 0 END,
            NULL);

    /* ---------- 4.9 Balance check for the test admin ----------
       For accounts we created, we know the opening balance, so here we
       CAN check: balance = opening + income - expense - out + in.
       (Not for the sample data: the opening balance is not stored.) */
    SET @Cnt = (SELECT COUNT(*)
                FROM (VALUES (@TWallet, CAST(1000.00 AS DECIMAL(18,2))),
                             (@TBank,   CAST( 500.00 AS DECIMAL(18,2)))) AS o(AccountId, Opening)
                JOIN dbo.Accounts AS a ON a.Id = o.AccountId
                WHERE a.Balance <> o.Opening
                      + ISNULL((SELECT SUM(SignedAmount) FROM dbo.vw_TransactionDetails AS t WHERE t.AccountId = a.Id), 0)
                      - ISNULL((SELECT SUM(Amount) FROM dbo.Transfers AS tr WHERE tr.FromAccountId = a.Id), 0)
                      + ISNULL((SELECT SUM(Amount) FROM dbo.Transfers AS tr WHERE tr.ToAccountId   = a.Id), 0));
    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'Integrity', N'Test accounts: balance = opening + income - expense - transfers out + transfers in',
            CASE WHEN @Cnt = 0 THEN 1 ELSE 0 END, CONCAT(@Cnt, N' account(s) differ'));

END TRY
BEGIN CATCH
    -- Read the error first, then roll back, then write the result.
    -- (A failed transaction can be "doomed": it allows no writes until
    -- it is rolled back, so the INSERT must come after the ROLLBACK.)
    SELECT @Err = ERROR_NUMBER(),
           @ErrMsg = CONCAT(N'Error ', ERROR_NUMBER(), N' at line ', ERROR_LINE(), N': ', ERROR_MESSAGE(),
                            N' (the remaining Part 4 tests were skipped)');
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

    INSERT INTO @Results (Section, TestName, Passed, Detail)
    VALUES (N'Part 4', N'Write tests ran to the end without an unexpected error', 0, @ErrMsg);
END CATCH;

-- Undo every change made in Part 4 (normal path)
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;


/* =====================================================================
   PART 5 - The data is exactly as it was before the tests
   ===================================================================== */
SET @SnapNow = CONCAT(
    (SELECT COUNT(*) FROM dbo.Admins), N'|',
    (SELECT COUNT(*) FROM dbo.Accounts), N'|',
    (SELECT COUNT(*) FROM dbo.Categories), N'|',
    (SELECT COUNT(*) FROM dbo.Transactions), N'|',
    (SELECT COUNT(*) FROM dbo.Transfers), N'|',
    (SELECT COUNT(*) FROM dbo.Budgets), N'|',
    (SELECT SUM(Balance) FROM dbo.Accounts), N'|',
    (SELECT CHECKSUM_AGG(CHECKSUM(Id, Balance, IsActive, Name, AccountType)) FROM dbo.Accounts), N'|',
    (SELECT CHECKSUM_AGG(CHECKSUM(Id, LimitAmount)) FROM dbo.Budgets));

INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Rollback', N'All test data was rolled back (row counts, balances and budgets unchanged)',
        CASE WHEN @SnapNow = @SnapStart
                  AND NOT EXISTS (SELECT 1 FROM dbo.Admins
                                  WHERE Email IN (N'test.admin@financetracker.test',
                                                  N'other.admin@financetracker.test',
                                                  N'dup.test@financetracker.test'))
             THEN 1 ELSE 0 END,
        CONCAT(N'Before ', @SnapStart, N', after ', @SnapNow));


/* =====================================================================
   PART 6 - Reseed identities, print results, fail if needed
   ---------------------------------------------------------------------
   Rolled-back inserts still used up identity values. RESEED sets the
   current identity back to the highest Id in each table, so the next
   row gets MAX(Id) + 1 and no gap is left. Reseeding to MAX(Id) can
   never create a duplicate Id.
   ===================================================================== */
DECLARE @MaxId INT;

SET @MaxId = (SELECT ISNULL(MAX(Id), 0) FROM dbo.Admins);
DBCC CHECKIDENT (N'dbo.Admins', RESEED, @MaxId) WITH NO_INFOMSGS;
SET @MaxId = (SELECT ISNULL(MAX(Id), 0) FROM dbo.Accounts);
DBCC CHECKIDENT (N'dbo.Accounts', RESEED, @MaxId) WITH NO_INFOMSGS;
SET @MaxId = (SELECT ISNULL(MAX(Id), 0) FROM dbo.Categories);
DBCC CHECKIDENT (N'dbo.Categories', RESEED, @MaxId) WITH NO_INFOMSGS;
SET @MaxId = (SELECT ISNULL(MAX(Id), 0) FROM dbo.Transactions);
DBCC CHECKIDENT (N'dbo.Transactions', RESEED, @MaxId) WITH NO_INFOMSGS;
SET @MaxId = (SELECT ISNULL(MAX(Id), 0) FROM dbo.Transfers);
DBCC CHECKIDENT (N'dbo.Transfers', RESEED, @MaxId) WITH NO_INFOMSGS;
SET @MaxId = (SELECT ISNULL(MAX(Id), 0) FROM dbo.Budgets);
DBCC CHECKIDENT (N'dbo.Budgets', RESEED, @MaxId) WITH NO_INFOMSGS;

SET @Cnt = (SELECT COUNT(*)
            FROM (VALUES (N'dbo.Admins',       (SELECT MAX(Id) FROM dbo.Admins)),
                         (N'dbo.Accounts',     (SELECT MAX(Id) FROM dbo.Accounts)),
                         (N'dbo.Categories',   (SELECT MAX(Id) FROM dbo.Categories)),
                         (N'dbo.Transactions', (SELECT MAX(Id) FROM dbo.Transactions)),
                         (N'dbo.Transfers',    (SELECT MAX(Id) FROM dbo.Transfers)),
                         (N'dbo.Budgets',      (SELECT MAX(Id) FROM dbo.Budgets))) AS v(TableName, MaxId)
            WHERE v.MaxId IS NOT NULL AND IDENT_CURRENT(v.TableName) <> v.MaxId);
INSERT INTO @Results (Section, TestName, Passed, Detail)
VALUES (N'Identity', N'Every identity is reseeded to its table''s highest Id (no gaps)',
        CASE WHEN @Cnt = 0 THEN 1 ELSE 0 END, CONCAT(@Cnt, N' table(s) differ'));

/* ---------- Print every result ---------- */
DECLARE @Line NVARCHAR(2000);
DECLARE @R INT = 1;
DECLARE @RCount INT = (SELECT MAX(Id) FROM @Results);
DECLARE @Total INT = (SELECT COUNT(*) FROM @Results);
DECLARE @Failed INT = (SELECT COUNT(*) FROM @Results WHERE Passed = 0);

PRINT N'';
PRINT N'Results';
PRINT N'-------';
WHILE @R <= @RCount
BEGIN
    SELECT @Line = CONCAT(CASE WHEN Passed = 1 THEN N'PASS  ' ELSE N'FAIL  ' END,
                          N'[', Section, N'] ', TestName,
                          CASE WHEN Passed = 0 AND Detail IS NOT NULL THEN N'  -> ' + Detail ELSE N'' END)
    FROM @Results
    WHERE Id = @R;

    PRINT @Line;
    SET @R += 1;
END

PRINT N'';
PRINT CONCAT(N'Summary: ', @Total - @Failed, N' passed, ', @Failed, N' failed, ', @Total, N' total.');

IF @Failed > 0
BEGIN
    -- Severity 16 is an error, so sqlcmd -b exits with a non-zero code.
    RAISERROR(N'%d database test(s) failed. See the FAIL lines above.', 16, 1, @Failed);
END
ELSE
BEGIN
    PRINT N'All database tests passed.';
END
GO
