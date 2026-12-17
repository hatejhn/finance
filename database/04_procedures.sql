/* =====================================================================
   Finance Tracker - Script 04: Stored procedures (write side + logic)
   ---------------------------------------------------------------------
   All inserts, updates and balance math happen here. The Blazor app
   only calls these procedures.

   Error handling convention
   -------------------------
   Business rule failures are raised with THROW and an error number
   between 50001 and 50099. The app shows the message to the user as-is.

       50001  Account not found, not yours, or archived
       50002  Category not found
       50003  Category type does not match the transaction type
       50004  Not enough balance
       50005  Invalid amount
       50006  Transfer to the same account
       50007  Budget category must be an EXPENSE category
       50008  Invalid month or year
       50009  Duplicate name
       50010  Invalid account type
       50011  Email already registered
       50012  Invalid category type
       50013  Account still has money (archive check)

   SET XACT_ABORT ON makes SQL Server roll back the whole transaction
   on any run-time error, which keeps balance updates all-or-nothing.
   ===================================================================== */
USE FinanceTrackerDb;
GO

/* =====================================================================
   ADMINS
   ===================================================================== */

/* ---------------------------------------------------------------------
   sp_RegisterAdmin
   Creates a new Admin. The app hashes the password before calling.
   Returns the new Admin Id.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.sp_RegisterAdmin
    @FullName      NVARCHAR(100),
    @Email         NVARCHAR(150),
    @PasswordHash  NVARCHAR(256)
AS
BEGIN
    SET NOCOUNT ON;

    -- Step 1: clean up input
    SET @Email    = LOWER(LTRIM(RTRIM(@Email)));
    SET @FullName = LTRIM(RTRIM(@FullName));

    -- Step 2: email must be unique (the UNIQUE constraint also enforces this)
    IF EXISTS (SELECT 1 FROM dbo.Admins WHERE Email = @Email)
        THROW 50011, N'An account with this email already exists.', 1;

    -- Step 3: insert and return the new Id
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash)
    VALUES (@FullName, @Email, @PasswordHash);

    SELECT CAST(SCOPE_IDENTITY() AS INT) AS AdminId;
END
GO

/* ---------------------------------------------------------------------
   sp_GetAdminForLogin
   Returns the stored hash for an email so the app can verify the
   password. Returns no row when the email is unknown.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.sp_GetAdminForLogin
    @Email NVARCHAR(150)
AS
BEGIN
    SET NOCOUNT ON;

    SELECT Id AS AdminId, FullName, Email, PasswordHash
    FROM dbo.Admins
    WHERE Email = LOWER(LTRIM(RTRIM(@Email)));
END
GO

/* =====================================================================
   ACCOUNTS
   ===================================================================== */

/* ---------------------------------------------------------------------
   sp_AddAccount
   Adds a new money source. @OpeningBalance sets the starting amount
   already in the account (for example cash on hand today).
   Returns the new Account Id.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.sp_AddAccount
    @AdminId         INT,
    @Name            NVARCHAR(100),
    @AccountType     NVARCHAR(20),
    @OpeningBalance  DECIMAL(18,2) = 0
AS
BEGIN
    SET NOCOUNT ON;

    SET @Name = LTRIM(RTRIM(@Name));

    -- Step 1: validate input against the table rules with friendly messages
    IF @AccountType IS NULL OR @AccountType NOT IN (N'Cash', N'Bank', N'E-Wallet', N'Savings')
        THROW 50010, N'Account type must be Cash, Bank, E-Wallet or Savings.', 1;

    IF ISNULL(@OpeningBalance, 0) < 0
        THROW 50005, N'Opening balance cannot be negative.', 1;

    -- Step 2: names are unique per Admin (archived accounts keep their name)
    IF EXISTS (SELECT 1 FROM dbo.Accounts WHERE AdminId = @AdminId AND Name = @Name)
        THROW 50009, N'You already have an account with this name. Archived accounts keep their names.', 1;

    -- Step 3: insert and return the new Id
    INSERT INTO dbo.Accounts (AdminId, Name, AccountType, Balance)
    VALUES (@AdminId, @Name, @AccountType, ISNULL(@OpeningBalance, 0));

    SELECT CAST(SCOPE_IDENTITY() AS INT) AS AccountId;
END
GO

/* ---------------------------------------------------------------------
   sp_UpdateAccount
   Renames an active account or changes its type. The balance is never
   edited directly; it only changes through transactions and transfers.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.sp_UpdateAccount
    @AdminId      INT,
    @AccountId    INT,
    @Name         NVARCHAR(100),
    @AccountType  NVARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;

    SET @Name = LTRIM(RTRIM(@Name));

    -- Step 1: the account must exist, belong to this Admin and be active
    IF NOT EXISTS (SELECT 1 FROM dbo.Accounts WHERE Id = @AccountId AND AdminId = @AdminId AND IsActive = 1)
        THROW 50001, N'Account not found or already archived.', 1;

    IF @AccountType IS NULL OR @AccountType NOT IN (N'Cash', N'Bank', N'E-Wallet', N'Savings')
        THROW 50010, N'Account type must be Cash, Bank, E-Wallet or Savings.', 1;

    -- Step 2: the new name must not clash with another account of this Admin
    IF EXISTS (SELECT 1 FROM dbo.Accounts WHERE AdminId = @AdminId AND Name = @Name AND Id <> @AccountId)
        THROW 50009, N'You already have an account with this name.', 1;

    -- Step 3: save
    UPDATE dbo.Accounts
    SET Name = @Name, AccountType = @AccountType
    WHERE Id = @AccountId AND AdminId = @AdminId;
END
GO

/* ---------------------------------------------------------------------
   sp_ArchiveAccount
   Soft delete: sets IsActive = 0 so past transactions and transfers
   stay intact. An account that still holds money cannot be archived;
   move the money out with a transfer first.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.sp_ArchiveAccount
    @AdminId    INT,
    @AccountId  INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Balance DECIMAL(18,2);

    SELECT @Balance = Balance
    FROM dbo.Accounts
    WHERE Id = @AccountId AND AdminId = @AdminId AND IsActive = 1;

    -- Step 1: the account must exist, belong to this Admin and be active
    IF @Balance IS NULL
        THROW 50001, N'Account not found or already archived.', 1;

    -- Step 2: do not hide money inside an archived account
    IF @Balance > 0
        THROW 50013, N'This account still has money. Transfer the balance to another account before archiving it.', 1;

    -- Step 3: archive
    UPDATE dbo.Accounts
    SET IsActive = 0
    WHERE Id = @AccountId AND AdminId = @AdminId;
END
GO

/* =====================================================================
   CATEGORIES
   ===================================================================== */

/* ---------------------------------------------------------------------
   sp_AddCategory
   Adds an INCOME or EXPENSE category. Returns the new Category Id.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.sp_AddCategory
    @Name          NVARCHAR(50),
    @CategoryType  NVARCHAR(10),
    @Description   NVARCHAR(200) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SET @Name         = LTRIM(RTRIM(@Name));
    SET @CategoryType = UPPER(LTRIM(RTRIM(@CategoryType)));

    IF @CategoryType IS NULL OR @CategoryType NOT IN (N'INCOME', N'EXPENSE')
        THROW 50012, N'Category type must be INCOME or EXPENSE.', 1;

    IF EXISTS (SELECT 1 FROM dbo.Categories WHERE Name = @Name AND CategoryType = @CategoryType)
        THROW 50009, N'A category with this name and type already exists.', 1;

    INSERT INTO dbo.Categories (Name, CategoryType, Description)
    VALUES (@Name, @CategoryType, NULLIF(LTRIM(RTRIM(@Description)), N''));

    SELECT CAST(SCOPE_IDENTITY() AS INT) AS CategoryId;
END
GO

/* ---------------------------------------------------------------------
   sp_UpdateCategory
   Changes a category's name or description. The type (INCOME/EXPENSE)
   is fixed after creation so past entries never change meaning.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.sp_UpdateCategory
    @CategoryId   INT,
    @Name         NVARCHAR(50),
    @Description  NVARCHAR(200) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @CategoryType NVARCHAR(10);
    SET @Name = LTRIM(RTRIM(@Name));

    SELECT @CategoryType = CategoryType FROM dbo.Categories WHERE Id = @CategoryId;

    IF @CategoryType IS NULL
        THROW 50002, N'Category not found.', 1;

    IF EXISTS (SELECT 1 FROM dbo.Categories
               WHERE Name = @Name AND CategoryType = @CategoryType AND Id <> @CategoryId)
        THROW 50009, N'A category with this name and type already exists.', 1;

    UPDATE dbo.Categories
    SET Name = @Name, Description = NULLIF(LTRIM(RTRIM(@Description)), N'')
    WHERE Id = @CategoryId;
END
GO

/* =====================================================================
   TRANSACTIONS
   ===================================================================== */

/* ---------------------------------------------------------------------
   sp_RecordTransaction
   Records one income or expense entry and updates the account balance
   in the same database transaction.

   Steps
     1. Validate the amount and type.
     2. Lock the account row (UPDLOCK, HOLDLOCK) so two expenses saved
        at the same moment cannot both pass the balance check.
     3. Check the account is active and belongs to this Admin.
     4. Check the category exists and matches the transaction type.
     5. Block an expense larger than the balance.
     6. Insert the entry, then add or subtract the amount.
     7. COMMIT, or ROLLBACK everything in CATCH and re-throw the error.
   Returns the new Transaction Id and the account's new balance.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.sp_RecordTransaction
    @AdminId          INT,
    @AccountId        INT,
    @CategoryId       INT,
    @TransactionType  NVARCHAR(10),
    @Amount           DECIMAL(18,2),
    @TransactionDate  DATE          = NULL,
    @Notes            NVARCHAR(250) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Balance      DECIMAL(18,2);
    DECLARE @CategoryType NVARCHAR(10);
    DECLARE @NewId        INT;

    SET @TransactionType = UPPER(LTRIM(RTRIM(@TransactionType)));

    BEGIN TRY
        -- Step 1: basic input checks
        IF @Amount IS NULL OR @Amount <= 0
            THROW 50005, N'Amount must be greater than zero.', 1;

        IF @TransactionType IS NULL OR @TransactionType NOT IN (N'INCOME', N'EXPENSE')
            THROW 50012, N'Transaction type must be INCOME or EXPENSE.', 1;

        BEGIN TRANSACTION;

        -- Step 2 and 3: lock and read the account
        SELECT @Balance = Balance
        FROM dbo.Accounts WITH (UPDLOCK, HOLDLOCK)
        WHERE Id = @AccountId AND AdminId = @AdminId AND IsActive = 1;

        IF @Balance IS NULL
            THROW 50001, N'The selected account was not found or is archived.', 1;

        -- Step 4: the category must match the entry type
        SELECT @CategoryType = CategoryType FROM dbo.Categories WHERE Id = @CategoryId;

        IF @CategoryType IS NULL
            THROW 50002, N'The selected category was not found.', 1;

        IF @CategoryType <> @TransactionType
            THROW 50003, N'The category type does not match the entry type. Pick an income category for income and an expense category for expenses.', 1;

        -- Step 5: never let a balance drop below zero
        IF @TransactionType = N'EXPENSE' AND @Amount > @Balance
        BEGIN
            DECLARE @Msg NVARCHAR(400) =
                N'Not enough money in this account. Available balance is '
                + FORMAT(@Balance, N'N2') + N'.';
            THROW 50004, @Msg, 1;
        END

        -- Step 6: insert the entry and update the balance
        INSERT INTO dbo.Transactions
            (AccountId, CategoryId, AdminId, TransactionType, Amount, TransactionDate, Notes)
        VALUES
            (@AccountId, @CategoryId, @AdminId, @TransactionType, @Amount,
             ISNULL(@TransactionDate, CAST(GETDATE() AS DATE)),
             NULLIF(LTRIM(RTRIM(@Notes)), N''));

        SET @NewId = CAST(SCOPE_IDENTITY() AS INT);

        UPDATE dbo.Accounts
        SET Balance = Balance + CASE WHEN @TransactionType = N'INCOME' THEN @Amount ELSE -@Amount END
        WHERE Id = @AccountId;

        -- Step 7: save everything
        COMMIT TRANSACTION;

        SELECT @NewId AS TransactionId,
               (SELECT Balance FROM dbo.Accounts WHERE Id = @AccountId) AS NewBalance;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;  -- send the original error back to the app
    END CATCH
END
GO

/* =====================================================================
   TRANSFERS
   ===================================================================== */

/* ---------------------------------------------------------------------
   sp_TransferFunds
   Moves money from one account to another as one all-or-nothing step.
   Transfers are not income or spending, so they are stored in the
   Transfers table and never touch the monthly totals.

   Steps
     1. Validate the amount and that the two accounts are different.
     2. Lock both account rows, always in Id order, to avoid deadlocks.
     3. Check both accounts are active and belong to this Admin.
     4. Check the source account has enough money.
     5. Insert the transfer, subtract from source, add to destination.
     6. COMMIT, or ROLLBACK everything in CATCH and re-throw the error.
   Returns the new Transfer Id.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.sp_TransferFunds
    @AdminId        INT,
    @FromAccountId  INT,
    @ToAccountId    INT,
    @Amount         DECIMAL(18,2),
    @TransferDate   DATE          = NULL,
    @Notes          NVARCHAR(250) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @FromBalance DECIMAL(18,2);
    DECLARE @ToExists    BIT = 0;
    DECLARE @NewId       INT;

    BEGIN TRY
        -- Step 1: basic input checks
        IF @Amount IS NULL OR @Amount <= 0
            THROW 50005, N'Amount must be greater than zero.', 1;

        IF @FromAccountId IS NULL OR @ToAccountId IS NULL
            THROW 50001, N'Choose both a source and a destination account.', 1;

        IF @FromAccountId = @ToAccountId
            THROW 50006, N'Choose two different accounts for a transfer.', 1;

        BEGIN TRANSACTION;

        -- Step 2: lock both rows one at a time, lowest Id first. Two transfers
        -- in opposite directions (A->B and B->A) then always lock in the same
        -- order, so they wait for each other instead of deadlocking.
        DECLARE @FirstId  INT = CASE WHEN @FromAccountId < @ToAccountId THEN @FromAccountId ELSE @ToAccountId END;
        DECLARE @SecondId INT = CASE WHEN @FromAccountId < @ToAccountId THEN @ToAccountId ELSE @FromAccountId END;
        DECLARE @Lock INT;

        SELECT @Lock = Id FROM dbo.Accounts WITH (UPDLOCK, HOLDLOCK) WHERE Id = @FirstId;
        SELECT @Lock = Id FROM dbo.Accounts WITH (UPDLOCK, HOLDLOCK) WHERE Id = @SecondId;

        -- Step 3: both accounts must be active and owned by this Admin
        SELECT @FromBalance = Balance
        FROM dbo.Accounts
        WHERE Id = @FromAccountId AND AdminId = @AdminId AND IsActive = 1;

        IF EXISTS (SELECT 1 FROM dbo.Accounts
                   WHERE Id = @ToAccountId AND AdminId = @AdminId AND IsActive = 1)
            SET @ToExists = 1;

        IF @FromBalance IS NULL
            THROW 50001, N'The source account was not found or is archived.', 1;

        IF @ToExists = 0
            THROW 50001, N'The destination account was not found or is archived.', 1;

        -- Step 4: the source must cover the full amount
        IF @Amount > @FromBalance
        BEGIN
            DECLARE @Msg NVARCHAR(400) =
                N'Not enough money in the source account. Available balance is '
                + FORMAT(@FromBalance, N'N2') + N'.';
            THROW 50004, @Msg, 1;
        END

        -- Step 5: record the transfer and move the money
        INSERT INTO dbo.Transfers (FromAccountId, ToAccountId, AdminId, Amount, TransferDate, Notes)
        VALUES (@FromAccountId, @ToAccountId, @AdminId, @Amount,
                ISNULL(@TransferDate, CAST(GETDATE() AS DATE)),
                NULLIF(LTRIM(RTRIM(@Notes)), N''));

        SET @NewId = CAST(SCOPE_IDENTITY() AS INT);

        UPDATE dbo.Accounts SET Balance = Balance - @Amount WHERE Id = @FromAccountId;
        UPDATE dbo.Accounts SET Balance = Balance + @Amount WHERE Id = @ToAccountId;

        -- Step 6: save everything
        COMMIT TRANSACTION;

        SELECT @NewId AS TransferId;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* =====================================================================
   BUDGETS
   ===================================================================== */

/* ---------------------------------------------------------------------
   sp_SetMonthlyBudget
   Adds a monthly limit for an EXPENSE category, or updates the limit
   when one already exists for that Admin, category, month and year.
   Returns the Budget Id.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.sp_SetMonthlyBudget
    @AdminId      INT,
    @CategoryId   INT,
    @BudgetMonth  TINYINT,
    @BudgetYear   SMALLINT,
    @LimitAmount  DECIMAL(18,2)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @CategoryType NVARCHAR(10);
    DECLARE @BudgetId     INT;

    BEGIN TRY
        -- Step 1: validate input
        IF @LimitAmount IS NULL OR @LimitAmount <= 0
            THROW 50005, N'Limit must be greater than zero.', 1;

        IF @BudgetMonth IS NULL OR @BudgetYear IS NULL OR @BudgetMonth NOT BETWEEN 1 AND 12 OR @BudgetYear < 2020
            THROW 50008, N'Choose a month from 1 to 12 and a year from 2020 onward.', 1;

        -- Step 2: only expense categories can have a spending limit
        SELECT @CategoryType = CategoryType FROM dbo.Categories WHERE Id = @CategoryId;

        IF @CategoryType IS NULL
            THROW 50002, N'The selected category was not found.', 1;

        IF @CategoryType <> N'EXPENSE'
            THROW 50007, N'Budgets can only be set for expense categories.', 1;

        BEGIN TRANSACTION;

        -- Step 3: update when it exists, insert otherwise (row is locked
        -- so two saves at once cannot both insert)
        SELECT @BudgetId = Id
        FROM dbo.Budgets WITH (UPDLOCK, HOLDLOCK)
        WHERE AdminId = @AdminId AND CategoryId = @CategoryId
          AND BudgetMonth = @BudgetMonth AND BudgetYear = @BudgetYear;

        IF @BudgetId IS NOT NULL
        BEGIN
            UPDATE dbo.Budgets SET LimitAmount = @LimitAmount WHERE Id = @BudgetId;
        END
        ELSE
        BEGIN
            INSERT INTO dbo.Budgets (CategoryId, AdminId, BudgetMonth, BudgetYear, LimitAmount)
            VALUES (@CategoryId, @AdminId, @BudgetMonth, @BudgetYear, @LimitAmount);
            SET @BudgetId = CAST(SCOPE_IDENTITY() AS INT);
        END

        COMMIT TRANSACTION;

        SELECT @BudgetId AS BudgetId;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_DeleteBudget
   Removes a monthly limit. Budgets hold no history, so a hard delete
   is safe here.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.sp_DeleteBudget
    @AdminId   INT,
    @BudgetId  INT
AS
BEGIN
    SET NOCOUNT ON;

    DELETE FROM dbo.Budgets WHERE Id = @BudgetId AND AdminId = @AdminId;

    IF @@ROWCOUNT = 0
        THROW 50002, N'Budget not found.', 1;
END
GO

/* =====================================================================
   DASHBOARD
   ===================================================================== */

/* ---------------------------------------------------------------------
   sp_GetDashboardSummary
   One row of summary numbers for the chosen month:
     TotalBalance      sum of balances across active accounts
     ActiveAccounts    number of active accounts
     MonthlyIncome     income entries in the month
     MonthlyExpenses   expense entries in the month
     NetSavings        income minus expenses
     BudgetsNearLimit  budgets at 80% to 99.99% used
     BudgetsOverLimit  budgets at 100% or more
   Transfers are not included in income or expenses.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.sp_GetDashboardSummary
    @AdminId  INT,
    @Month    TINYINT  = NULL,
    @Year     SMALLINT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    -- Default to the current month
    SET @Month = ISNULL(@Month, MONTH(GETDATE()));
    SET @Year  = ISNULL(@Year,  YEAR(GETDATE()));

    DECLARE @MonthStart DATE = DATEFROMPARTS(@Year, @Month, 1);
    DECLARE @NextMonth  DATE = DATEADD(MONTH, 1, @MonthStart);

    DECLARE @TotalBalance DECIMAL(18,2), @ActiveAccounts INT;
    DECLARE @Income DECIMAL(18,2), @Expenses DECIMAL(18,2);
    DECLARE @Near INT, @Over INT;

    SELECT @TotalBalance   = ISNULL(SUM(Balance), 0),
           @ActiveAccounts = COUNT(*)
    FROM dbo.vw_AccountSummary
    WHERE AdminId = @AdminId;

    -- Date range filter (not MONTH()/YEAR()) so the index can be used
    SELECT @Income   = ISNULL(SUM(CASE WHEN TransactionType = N'INCOME'  THEN Amount END), 0),
           @Expenses = ISNULL(SUM(CASE WHEN TransactionType = N'EXPENSE' THEN Amount END), 0)
    FROM dbo.Transactions
    WHERE AdminId = @AdminId
      AND TransactionDate >= @MonthStart
      AND TransactionDate <  @NextMonth;

    SELECT @Near = ISNULL(SUM(CASE WHEN BudgetStatus = N'Near Limit' THEN 1 ELSE 0 END), 0),
           @Over = ISNULL(SUM(CASE WHEN BudgetStatus = N'Over Limit' THEN 1 ELSE 0 END), 0)
    FROM dbo.vw_MonthlyBudgetStatus
    WHERE AdminId = @AdminId AND BudgetMonth = @Month AND BudgetYear = @Year;

    SELECT @TotalBalance        AS TotalBalance,
           @ActiveAccounts      AS ActiveAccounts,
           @Income              AS MonthlyIncome,
           @Expenses            AS MonthlyExpenses,
           @Income - @Expenses  AS NetSavings,
           @Near                AS BudgetsNearLimit,
           @Over                AS BudgetsOverLimit,
           @Month               AS SummaryMonth,
           @Year                AS SummaryYear;
END
GO
