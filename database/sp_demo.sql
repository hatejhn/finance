/* =====================================================================
   Finance Tracker - Database walkthrough for the defense
   ---------------------------------------------------------------------
   Shows every view and every stored procedure with good and bad input.
   Nothing is saved:
     - Section 2 runs the calls that FAIL. They run outside any
       transaction on purpose: each procedure rolls back its own work
       and THROWs an error, so nothing changes. (If they ran inside our
       own transaction, the procedure's ROLLBACK would also cancel our
       transaction, because SQL Server rolls back every open level.)
     - Section 3 runs the calls that SUCCEED inside BEGIN TRAN ...
       ROLLBACK. A procedure's own COMMIT only closes its inner level,
       so our final ROLLBACK undoes everything.
     - Section 4 resets the identity counters used by the rolled-back
       rows, so the next real row has no Id gap.

   How to run
       docker compose cp database/sp_demo.sql db:/tmp/sp_demo.sql
       docker compose exec db bash -c '/opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -b -W -i /tmp/sp_demo.sql'
   Inside a container that mounts ./database at /database:
       /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -b -W -i /database/sp_demo.sql
   (-W trims trailing spaces so the result tables are easier to read.)
   Related Makefile targets: make test-db (automated tests), make backup.

   You can also open this file in Azure Data Studio or VS Code (mssql
   extension), connect to localhost,1433 as sa, and run one section at
   a time: select the lines from a section header down to its GO.

   Needs the sample data from 05_seed.sql (demo admin
   admin@financetracker.local and its four accounts).
   ===================================================================== */
USE FinanceTrackerDb;
GO

SET NOCOUNT ON;

PRINT '=====================================================================';
PRINT 'Finance Tracker database walkthrough';
PRINT '=====================================================================';

IF NOT EXISTS (SELECT 1 FROM dbo.Admins WHERE Email = N'admin@financetracker.local')
    RAISERROR(N'Demo admin not found. Run 05_seed.sql (or make reset) first.', 16, 1);
GO


/* =====================================================================
   SECTION 1 - Views (read side)
   The app never reads tables directly. Every page reads one of these
   views and always filters by AdminId.
   ===================================================================== */
SET NOCOUNT ON;
DECLARE @AdminId INT = (SELECT Id FROM dbo.Admins WHERE Email = N'admin@financetracker.local');

PRINT '';
PRINT '---------------------------------------------------------------------';
PRINT 'SECTION 1: Views';
PRINT '---------------------------------------------------------------------';

PRINT '';
PRINT '1.1 vw_AccountSummary: active accounts with live balance and activity counts';
SELECT AccountId, AccountName, AccountType, Balance, TransactionCount, TransferCount, LastActivityDate
FROM dbo.vw_AccountSummary
WHERE AdminId = @AdminId
ORDER BY AccountName;

PRINT '';
PRINT '1.2 vw_TransactionDetails: income and expense history (latest 10)';
PRINT '    SignedAmount is + for income and - for expenses.';
SELECT TOP (10) TransactionId, TransactionDate, AccountName, CategoryName, TransactionType, Amount, SignedAmount, Notes
FROM dbo.vw_TransactionDetails
WHERE AdminId = @AdminId
ORDER BY TransactionDate DESC, TransactionId DESC;

PRINT '';
PRINT '1.3 vw_TransferHistory: money moved between accounts (joins Accounts twice)';
SELECT TransferId, TransferDate, FromAccountName, ToAccountName, Amount, Notes
FROM dbo.vw_TransferHistory
WHERE AdminId = @AdminId
ORDER BY TransferDate DESC, TransferId DESC;

PRINT '';
PRINT '1.4 vw_MonthlyBudgetStatus: spent vs limit with a status label';
PRINT '    On Track below 80%, Near Limit from 80%, Over Limit from 100%.';
SELECT BudgetId, BudgetYear, BudgetMonth, CategoryName, LimitAmount, SpentAmount, RemainingAmount, PercentUsed, BudgetStatus
FROM dbo.vw_MonthlyBudgetStatus
WHERE AdminId = @AdminId
ORDER BY BudgetYear DESC, BudgetMonth DESC, CategoryName;

PRINT '';
PRINT '1.5 vw_CategoryList: shared categories and how often each is used';
SELECT CategoryId, CategoryName, CategoryType, UsageCount, Description
FROM dbo.vw_CategoryList
ORDER BY CategoryType, CategoryName;

PRINT '';
PRINT '1.6 sp_GetDashboardSummary: one row of numbers for this month';
PRINT '    Transfers are not counted as income or expenses.';
EXEC dbo.sp_GetDashboardSummary @AdminId = @AdminId;
GO


/* =====================================================================
   SECTION 2 - Bad input is rejected
   Each call is wrapped in TRY/CATCH so the script keeps going and we
   can print the error number and message. These run OUTSIDE any
   transaction (see the header).
   ===================================================================== */
SET NOCOUNT ON;
DECLARE @AdminId INT = (SELECT Id FROM dbo.Admins WHERE Email = N'admin@financetracker.local');
DECLARE @GCash   INT = (SELECT Id FROM dbo.Accounts WHERE AdminId = @AdminId AND Name = N'GCash');
DECLARE @Cash    INT = (SELECT Id FROM dbo.Accounts WHERE AdminId = @AdminId AND Name = N'Cash on Hand');
DECLARE @Bank    INT = (SELECT Id FROM dbo.Accounts WHERE AdminId = @AdminId AND Name = N'BDO Payroll');
DECLARE @Salary  INT = (SELECT Id FROM dbo.Categories WHERE Name = N'Salary' AND CategoryType = N'INCOME');
DECLARE @Food    INT = (SELECT Id FROM dbo.Categories WHERE Name = N'Food'   AND CategoryType = N'EXPENSE');
DECLARE @TooMuch DECIMAL(18,2);

IF @AdminId IS NULL OR @GCash IS NULL OR @Cash IS NULL OR @Bank IS NULL OR @Salary IS NULL OR @Food IS NULL
BEGIN
    RAISERROR(N'Sample accounts or categories not found. Run 05_seed.sql (or make reset) first.', 16, 1);
    RETURN;
END

PRINT '';
PRINT '---------------------------------------------------------------------';
PRINT 'SECTION 2: Bad input is rejected (error number and message)';
PRINT '---------------------------------------------------------------------';

/* ---------- Table constraints (direct INSERTs) ---------- */
PRINT '';
PRINT '2.1 CHECK constraint: an account balance cannot be negative (expect 547)';
BEGIN TRY
    INSERT INTO dbo.Accounts (AdminId, Name, AccountType, Balance)
    VALUES (@AdminId, N'Demo negative', N'Cash', -100.00);
    PRINT '    Unexpected: the row was accepted.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

PRINT '';
PRINT '2.2 UNIQUE constraint: the same email cannot register twice (expect 2627)';
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash)
    VALUES (N'Copy', N'admin@financetracker.local', N'x');
    PRINT '    Unexpected: the row was accepted.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

PRINT '';
PRINT '2.3 FOREIGN KEY: an entry must point to a real category (expect 547)';
BEGIN TRY
    INSERT INTO dbo.Transactions (AccountId, CategoryId, AdminId, TransactionType, Amount)
    VALUES (@GCash, -1, @AdminId, N'EXPENSE', 10.00);
    PRINT '    Unexpected: the row was accepted.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

/* ---------- sp_RecordTransaction ---------- */
PRINT '';
PRINT '2.4 sp_RecordTransaction: expense larger than the balance (expect 50004)';
PRINT '    GCash balance before:';
SELECT Name, Balance FROM dbo.Accounts WHERE Id = @GCash;

SET @TooMuch = (SELECT Balance FROM dbo.Accounts WHERE Id = @GCash) + 1000.00;
BEGIN TRY
    EXEC dbo.sp_RecordTransaction @AdminId, @GCash, @Food, N'EXPENSE', @TooMuch, NULL, N'Demo: too much';
    PRINT '    Unexpected: the call succeeded.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

PRINT '    GCash balance after (unchanged, the procedure rolled back):';
SELECT Name, Balance FROM dbo.Accounts WHERE Id = @GCash;

PRINT '';
PRINT '2.5 sp_RecordTransaction: income category used for an expense (expect 50003)';
BEGIN TRY
    EXEC dbo.sp_RecordTransaction @AdminId, @GCash, @Salary, N'EXPENSE', 100.00;
    PRINT '    Unexpected: the call succeeded.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

PRINT '';
PRINT '2.6 sp_RecordTransaction: amount of zero (expect 50005)';
BEGIN TRY
    EXEC dbo.sp_RecordTransaction @AdminId, @GCash, @Food, N'EXPENSE', 0;
    PRINT '    Unexpected: the call succeeded.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

PRINT '';
PRINT '2.7 sp_RecordTransaction: account that is not this admin''s (expect 50001)';
BEGIN TRY
    -- AdminId -1 owns no account, so the GCash account is "not yours"
    EXEC dbo.sp_RecordTransaction -1, @GCash, @Food, N'EXPENSE', 10.00;
    PRINT '    Unexpected: the call succeeded.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

PRINT '';
PRINT '2.8 sp_RecordTransaction: category that does not exist (expect 50002)';
BEGIN TRY
    EXEC dbo.sp_RecordTransaction @AdminId, @GCash, -1, N'EXPENSE', 10.00;
    PRINT '    Unexpected: the call succeeded.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

/* ---------- sp_TransferFunds ---------- */
PRINT '';
PRINT '2.9 sp_TransferFunds: more than the source account holds (expect 50004)';
SET @TooMuch = (SELECT Balance FROM dbo.Accounts WHERE Id = @Cash) + 1000.00;
BEGIN TRY
    EXEC dbo.sp_TransferFunds @AdminId, @Cash, @GCash, @TooMuch;
    PRINT '    Unexpected: the call succeeded.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

PRINT '';
PRINT '2.10 sp_TransferFunds: same account on both sides (expect 50006)';
BEGIN TRY
    EXEC dbo.sp_TransferFunds @AdminId, @Cash, @Cash, 100.00;
    PRINT '    Unexpected: the call succeeded.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

/* ---------- sp_SetMonthlyBudget ---------- */
PRINT '';
PRINT '2.11 sp_SetMonthlyBudget: budget on an income category (expect 50007)';
BEGIN TRY
    EXEC dbo.sp_SetMonthlyBudget @AdminId, @Salary, 1, 2030, 1000.00;
    PRINT '    Unexpected: the call succeeded.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

PRINT '';
PRINT '2.12 sp_SetMonthlyBudget: month 13 (expect 50008)';
BEGIN TRY
    EXEC dbo.sp_SetMonthlyBudget @AdminId, @Food, 13, 2030, 1000.00;
    PRINT '    Unexpected: the call succeeded.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

/* ---------- Accounts ---------- */
PRINT '';
PRINT '2.13 sp_AddAccount: name already used by this admin (expect 50009)';
BEGIN TRY
    EXEC dbo.sp_AddAccount @AdminId, N'GCash', N'E-Wallet', 0;
    PRINT '    Unexpected: the call succeeded.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

PRINT '';
PRINT '2.14 sp_AddAccount: unknown account type (expect 50010)';
BEGIN TRY
    EXEC dbo.sp_AddAccount @AdminId, N'Demo crypto', N'Crypto', 0;
    PRINT '    Unexpected: the call succeeded.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

PRINT '';
PRINT '2.15 sp_ArchiveAccount: account that still has money (expect 50013)';
BEGIN TRY
    EXEC dbo.sp_ArchiveAccount @AdminId, @Bank;
    PRINT '    Unexpected: the call succeeded.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

/* ---------- Admins and categories ---------- */
PRINT '';
PRINT '2.16 sp_RegisterAdmin: email already registered, typed in upper case (expect 50011)';
BEGIN TRY
    -- The procedure trims and lower-cases the email before checking.
    EXEC dbo.sp_RegisterAdmin N'Copy', N'  ADMIN@FinanceTracker.local ', N'x';
    PRINT '    Unexpected: the call succeeded.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

PRINT '';
PRINT '2.17 sp_AddCategory: type other than INCOME or EXPENSE (expect 50012)';
BEGIN TRY
    EXEC dbo.sp_AddCategory N'Demo savings', N'SAVINGS';
    PRINT '    Unexpected: the call succeeded.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;

PRINT '';
PRINT '2.18 sp_DeleteBudget: budget that does not exist (expect 50002)';
BEGIN TRY
    EXEC dbo.sp_DeleteBudget @AdminId, -1;
    PRINT '    Unexpected: the call succeeded.';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'    Error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH;
GO


/* =====================================================================
   SECTION 3 - Good input works (inside BEGIN TRAN ... ROLLBACK)
   ===================================================================== */
SET NOCOUNT ON;
DECLARE @AdminId INT = (SELECT Id FROM dbo.Admins WHERE Email = N'admin@financetracker.local');
DECLARE @GCash   INT = (SELECT Id FROM dbo.Accounts WHERE AdminId = @AdminId AND Name = N'GCash');
DECLARE @Sales   INT = (SELECT Id FROM dbo.Categories WHERE Name = N'Sales'  AND CategoryType = N'INCOME');
DECLARE @Food    INT = (SELECT Id FROM dbo.Categories WHERE Name = N'Food'   AND CategoryType = N'EXPENSE');
DECLARE @Health  INT = (SELECT Id FROM dbo.Categories WHERE Name = N'Health' AND CategoryType = N'EXPENSE');
DECLARE @M       TINYINT  = MONTH(GETDATE());
DECLARE @Y       SMALLINT = YEAR(GETDATE());

DECLARE @Ids TABLE (Id INT);                                       -- procedures that return one Id
DECLARE @Rec TABLE (TransactionId INT, NewBalance DECIMAL(18,2));  -- sp_RecordTransaction
DECLARE @NewAdmin INT, @Piggy INT, @BudgetId INT, @CategoryId INT;

IF @AdminId IS NULL OR @GCash IS NULL OR @Sales IS NULL OR @Food IS NULL OR @Health IS NULL
BEGIN
    RAISERROR(N'Sample accounts or categories not found. Run 05_seed.sql (or make reset) first.', 16, 1);
    RETURN;
END

PRINT '';
PRINT '---------------------------------------------------------------------';
PRINT 'SECTION 3: Good input works (all inside one transaction, rolled back at the end)';
PRINT '---------------------------------------------------------------------';

BEGIN TRANSACTION;
BEGIN TRY

    /* ---------- Admins ---------- */
    PRINT '';
    PRINT '3.1 sp_RegisterAdmin: new admin (email is trimmed and lower-cased)';
    INSERT INTO @Ids EXEC dbo.sp_RegisterAdmin N'Demo Student', N'  Student@FinanceTracker.Demo ', N'demo-hash';
    SET @NewAdmin = (SELECT MAX(Id) FROM @Ids);
    DELETE FROM @Ids;
    SELECT Id AS NewAdminId, FullName, Email, CreatedAt FROM dbo.Admins WHERE Id = @NewAdmin;

    PRINT '';
    PRINT '3.2 sp_GetAdminForLogin: the app reads the stored hash to check the password';
    EXEC dbo.sp_GetAdminForLogin N'STUDENT@financetracker.demo';

    /* ---------- Accounts ---------- */
    PRINT '';
    PRINT '3.3 sp_AddAccount: new Cash account with an opening balance of 0';
    INSERT INTO @Ids EXEC dbo.sp_AddAccount @AdminId, N'Demo Coin Jar', N'Cash', 0;
    SET @Piggy = (SELECT MAX(Id) FROM @Ids);
    DELETE FROM @Ids;
    SELECT AccountId, AccountName, AccountType, Balance FROM dbo.vw_AccountSummary WHERE AccountId = @Piggy;

    PRINT '';
    PRINT '3.4 sp_UpdateAccount: rename it (the balance cannot be edited here)';
    EXEC dbo.sp_UpdateAccount @AdminId, @Piggy, N'Demo Piggy Bank', N'Savings';
    SELECT AccountId, AccountName, AccountType, Balance FROM dbo.vw_AccountSummary WHERE AccountId = @Piggy;

    /* ---------- Income and expense ---------- */
    PRINT '';
    PRINT '3.5 sp_RecordTransaction: income of 500 into the piggy bank';
    INSERT INTO @Rec EXEC dbo.sp_RecordTransaction @AdminId, @Piggy, @Sales, N'INCOME', 500.00, NULL, N'Demo: sold old books';
    SELECT TransactionId, NewBalance FROM @Rec;
    DELETE FROM @Rec;

    PRINT '';
    PRINT '3.6 sp_RecordTransaction: expense of 200 for Food from GCash';
    PRINT '    Food budget before:';
    SELECT CategoryName, LimitAmount, SpentAmount, PercentUsed, BudgetStatus
    FROM dbo.vw_MonthlyBudgetStatus
    WHERE AdminId = @AdminId AND CategoryId = @Food AND BudgetMonth = @M AND BudgetYear = @Y;

    INSERT INTO @Rec EXEC dbo.sp_RecordTransaction @AdminId, @GCash, @Food, N'EXPENSE', 200.00, NULL, N'Demo: snacks';
    SELECT TransactionId, NewBalance FROM @Rec;
    DELETE FROM @Rec;

    PRINT '    Food budget after (SpentAmount went up by 200):';
    SELECT CategoryName, LimitAmount, SpentAmount, PercentUsed, BudgetStatus
    FROM dbo.vw_MonthlyBudgetStatus
    WHERE AdminId = @AdminId AND CategoryId = @Food AND BudgetMonth = @M AND BudgetYear = @Y;

    /* ---------- Transfer ---------- */
    PRINT '';
    PRINT '3.7 sp_TransferFunds: move 300 from the piggy bank to GCash';
    PRINT '    Dashboard before:';
    EXEC dbo.sp_GetDashboardSummary @AdminId = @AdminId;

    INSERT INTO @Ids EXEC dbo.sp_TransferFunds @AdminId, @Piggy, @GCash, 300.00, NULL, N'Demo: top up wallet';
    SELECT TransferId, FromAccountName, ToAccountName, Amount
    FROM dbo.vw_TransferHistory WHERE TransferId = (SELECT MAX(Id) FROM @Ids);
    DELETE FROM @Ids;

    PRINT '    Dashboard after: TotalBalance, MonthlyIncome and MonthlyExpenses are the same.';
    PRINT '    A transfer only moves money between your own accounts.';
    EXEC dbo.sp_GetDashboardSummary @AdminId = @AdminId;

    /* ---------- Budgets ---------- */
    PRINT '';
    PRINT '3.8 sp_SetMonthlyBudget: add a Health budget of 1000, then change it to 900';
    INSERT INTO @Ids EXEC dbo.sp_SetMonthlyBudget @AdminId, @Health, @M, @Y, 1000.00;
    DELETE FROM @Ids;
    INSERT INTO @Ids EXEC dbo.sp_SetMonthlyBudget @AdminId, @Health, @M, @Y, 900.00;
    SET @BudgetId = (SELECT MAX(Id) FROM @Ids);
    DELETE FROM @Ids;
    PRINT '    Still one row: the second call updated the first one.';
    SELECT BudgetId, CategoryName, LimitAmount, SpentAmount, PercentUsed, BudgetStatus
    FROM dbo.vw_MonthlyBudgetStatus
    WHERE AdminId = @AdminId AND CategoryId = @Health AND BudgetMonth = @M AND BudgetYear = @Y;

    PRINT '';
    PRINT '3.9 sp_DeleteBudget: remove that budget';
    EXEC dbo.sp_DeleteBudget @AdminId, @BudgetId;
    SELECT COUNT(*) AS HealthBudgetsLeft
    FROM dbo.Budgets
    WHERE AdminId = @AdminId AND CategoryId = @Health AND BudgetMonth = @M AND BudgetYear = @Y;

    /* ---------- Categories ---------- */
    PRINT '';
    PRINT '3.10 sp_AddCategory and sp_UpdateCategory';
    INSERT INTO @Ids EXEC dbo.sp_AddCategory N'Demo Gifts', N'income', N'Money received as a gift';
    SET @CategoryId = (SELECT MAX(Id) FROM @Ids);
    DELETE FROM @Ids;
    EXEC dbo.sp_UpdateCategory @CategoryId, N'Demo Gifts and Prizes', N'Gifts, raffle and contest prizes';
    SELECT CategoryId, CategoryName, CategoryType, Description, UsageCount
    FROM dbo.vw_CategoryList WHERE CategoryId = @CategoryId;

    /* ---------- Archive ---------- */
    PRINT '';
    PRINT '3.11 sp_ArchiveAccount: empty the piggy bank (200 left) with a transfer, then archive it';
    INSERT INTO @Ids EXEC dbo.sp_TransferFunds @AdminId, @Piggy, @GCash, 200.00, NULL, N'Demo: empty before archive';
    DELETE FROM @Ids;
    EXEC dbo.sp_ArchiveAccount @AdminId, @Piggy;

    PRINT '    The archived account is no longer in vw_AccountSummary (0 rows):';
    SELECT COUNT(*) AS RowsInAccountSummary FROM dbo.vw_AccountSummary WHERE AccountId = @Piggy;
    PRINT '    Its history is kept in vw_TransactionDetails:';
    SELECT TransactionId, AccountName, AccountIsActive, CategoryName, SignedAmount, Notes
    FROM dbo.vw_TransactionDetails WHERE AccountId = @Piggy;

END TRY
BEGIN CATCH
    PRINT CONCAT(N'Unexpected error ', ERROR_NUMBER(), N' at line ', ERROR_LINE(), N': ', ERROR_MESSAGE());
END CATCH;

-- Undo everything from Section 3
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

PRINT '';
PRINT '3.12 After ROLLBACK: the demo admin''s accounts are back to how they were';
SELECT AccountName, AccountType, Balance
FROM dbo.vw_AccountSummary
WHERE AdminId = @AdminId
ORDER BY AccountName;

SELECT COUNT(*) AS DemoRowsLeft
FROM dbo.Admins
WHERE Email = N'student@financetracker.demo';
GO


/* =====================================================================
   SECTION 4 - Reset identity counters
   Rolled-back inserts still used up identity values. RESEED sets each
   counter back to the highest Id, so the next real row is MAX(Id) + 1.
   ===================================================================== */
SET NOCOUNT ON;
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

PRINT '';
PRINT '---------------------------------------------------------------------';
PRINT 'SECTION 4: identity counters reset. Walkthrough finished; no data was changed.';
PRINT '---------------------------------------------------------------------';
GO
