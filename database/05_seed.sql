/* =====================================================================
   Finance Tracker - Script 05: Sample data
   ---------------------------------------------------------------------
   Runs only when the Admins table is empty.
   All balances are built by calling the stored procedures, so the
   sample data follows the same rules as the app.

   Demo login
       Email:    admin@financetracker.local
       Password: Admin@123
   ===================================================================== */
USE FinanceTrackerDb;
GO

SET NOCOUNT ON;

IF EXISTS (SELECT 1 FROM dbo.Admins)
BEGIN
    PRINT 'Sample data already present. Skipping seed.';
    RETURN;
END

PRINT 'Seeding sample data...';

/* ---------------------------------------------------------------------
   Categories (shared list)
   --------------------------------------------------------------------- */
INSERT INTO dbo.Categories (Name, CategoryType, Description) VALUES
    (N'Salary',      N'INCOME',  N'Monthly pay from an employer'),
    (N'Sales',       N'INCOME',  N'Money from selling goods or services'),
    (N'Freelance',   N'INCOME',  N'Side projects and contract work'),
    (N'Interest',    N'INCOME',  N'Bank and savings interest'),
    (N'Food',        N'EXPENSE', N'Groceries, meals and coffee'),
    (N'Bills',       N'EXPENSE', N'Electricity, water, internet and phone'),
    (N'Travel',      N'EXPENSE', N'Fares, fuel and trips'),
    (N'Shopping',    N'EXPENSE', N'Clothes, gadgets and household items'),
    (N'Health',      N'EXPENSE', N'Medicine, checkups and insurance'),
    (N'Entertainment', N'EXPENSE', N'Movies, subscriptions and hobbies');

/* ---------------------------------------------------------------------
   Admin (password hash = PBKDF2-SHA256 of "Admin@123")
   --------------------------------------------------------------------- */
DECLARE @AdminId INT;
CREATE TABLE #Id (Id INT);

INSERT INTO #Id EXEC dbo.sp_RegisterAdmin
    @FullName     = N'Demo Admin',
    @Email        = N'admin@financetracker.local',
    @PasswordHash = N'PBKDF2-SHA256$100000$ARFAJu0TA0lPbfMxulIUXg==$x74jmqQY7P+3KoNfapo0vNc/yweZIlmZEjUrP9MAGS4=';
SELECT @AdminId = Id FROM #Id; DELETE FROM #Id;

/* ---------------------------------------------------------------------
   Accounts
   --------------------------------------------------------------------- */
DECLARE @Bank INT, @Cash INT, @Wallet INT, @Savings INT;

INSERT INTO #Id EXEC dbo.sp_AddAccount @AdminId, N'BDO Payroll',     N'Bank',     5000.00;
SELECT @Bank = Id FROM #Id; DELETE FROM #Id;
INSERT INTO #Id EXEC dbo.sp_AddAccount @AdminId, N'Cash on Hand',    N'Cash',     1500.00;
SELECT @Cash = Id FROM #Id; DELETE FROM #Id;
INSERT INTO #Id EXEC dbo.sp_AddAccount @AdminId, N'GCash',           N'E-Wallet',  800.00;
SELECT @Wallet = Id FROM #Id; DELETE FROM #Id;
INSERT INTO #Id EXEC dbo.sp_AddAccount @AdminId, N'Emergency Fund',  N'Savings', 20000.00;
SELECT @Savings = Id FROM #Id; DELETE FROM #Id;

/* ---------------------------------------------------------------------
   Category Ids
   --------------------------------------------------------------------- */
DECLARE @Salary INT    = (SELECT Id FROM dbo.Categories WHERE Name = N'Salary'    AND CategoryType = N'INCOME');
DECLARE @SalesC INT    = (SELECT Id FROM dbo.Categories WHERE Name = N'Sales'     AND CategoryType = N'INCOME');
DECLARE @Freelance INT = (SELECT Id FROM dbo.Categories WHERE Name = N'Freelance' AND CategoryType = N'INCOME');
DECLARE @Interest INT  = (SELECT Id FROM dbo.Categories WHERE Name = N'Interest'  AND CategoryType = N'INCOME');
DECLARE @Food INT      = (SELECT Id FROM dbo.Categories WHERE Name = N'Food'      AND CategoryType = N'EXPENSE');
DECLARE @Bills INT     = (SELECT Id FROM dbo.Categories WHERE Name = N'Bills'     AND CategoryType = N'EXPENSE');
DECLARE @Travel INT    = (SELECT Id FROM dbo.Categories WHERE Name = N'Travel'    AND CategoryType = N'EXPENSE');
DECLARE @Shop INT      = (SELECT Id FROM dbo.Categories WHERE Name = N'Shopping'  AND CategoryType = N'EXPENSE');
DECLARE @Health INT    = (SELECT Id FROM dbo.Categories WHERE Name = N'Health'    AND CategoryType = N'EXPENSE');
DECLARE @Fun INT       = (SELECT Id FROM dbo.Categories WHERE Name = N'Entertainment' AND CategoryType = N'EXPENSE');

/* ---------------------------------------------------------------------
   Dates relative to today so the dashboard always has current data
   --------------------------------------------------------------------- */
DECLARE @ThisMonth DATE = DATEFROMPARTS(YEAR(GETDATE()), MONTH(GETDATE()), 1);
DECLARE @LastMonth DATE = DATEADD(MONTH, -1, @ThisMonth);
DECLARE @Today     DATE = CAST(GETDATE() AS DATE);

-- Helper: a day in this month that is never later than today
DECLARE @D1 DATE = @ThisMonth;
DECLARE @D3 DATE = CASE WHEN DATEADD(DAY, 2,  @ThisMonth) > @Today THEN @Today ELSE DATEADD(DAY, 2,  @ThisMonth) END;
DECLARE @D5 DATE = CASE WHEN DATEADD(DAY, 4,  @ThisMonth) > @Today THEN @Today ELSE DATEADD(DAY, 4,  @ThisMonth) END;
DECLARE @D8 DATE = CASE WHEN DATEADD(DAY, 7,  @ThisMonth) > @Today THEN @Today ELSE DATEADD(DAY, 7,  @ThisMonth) END;
DECLARE @D12 DATE = CASE WHEN DATEADD(DAY, 11, @ThisMonth) > @Today THEN @Today ELSE DATEADD(DAY, 11, @ThisMonth) END;
DECLARE @D15 DATE = CASE WHEN DATEADD(DAY, 14, @ThisMonth) > @Today THEN @Today ELSE DATEADD(DAY, 14, @ThisMonth) END;

/* ---------------------------------------------------------------------
   Last month: income, expenses and a transfer
   (the procedures return a result set; #Sink swallows it)
   --------------------------------------------------------------------- */
CREATE TABLE #Sink (A INT, B DECIMAL(18,2) NULL);
CREATE TABLE #Sink1 (A INT);

INSERT INTO #Sink EXEC dbo.sp_RecordTransaction @AdminId, @Bank,   @Salary,    N'INCOME',  35000.00, @LastMonth,                     N'Monthly salary';
INSERT INTO #Sink EXEC dbo.sp_RecordTransaction @AdminId, @Wallet, @Freelance, N'INCOME',   6500.00, DATEADD(DAY, 9,  @LastMonth),   N'Logo design project';
INSERT INTO #Sink EXEC dbo.sp_RecordTransaction @AdminId, @Bank,   @Bills,     N'EXPENSE',  4200.00, DATEADD(DAY, 4,  @LastMonth),   N'Electricity and internet';
INSERT INTO #Sink EXEC dbo.sp_RecordTransaction @AdminId, @Cash,   @Food,      N'EXPENSE',  1250.00, DATEADD(DAY, 6,  @LastMonth),   N'Weekly groceries';
INSERT INTO #Sink EXEC dbo.sp_RecordTransaction @AdminId, @Wallet, @Travel,    N'EXPENSE',   680.00, DATEADD(DAY, 11, @LastMonth),   N'Grab rides';
INSERT INTO #Sink EXEC dbo.sp_RecordTransaction @AdminId, @Bank,   @Shop,      N'EXPENSE',  3100.00, DATEADD(DAY, 18, @LastMonth),   N'Running shoes';
INSERT INTO #Sink EXEC dbo.sp_RecordTransaction @AdminId, @Savings,@Interest,  N'INCOME',    120.50, DATEADD(DAY, 27, @LastMonth),   N'Quarterly interest';
INSERT INTO #Sink1 EXEC dbo.sp_TransferFunds    @AdminId, @Bank, @Savings, 8000.00, DATEADD(DAY, 2, @LastMonth), N'Monthly savings';

/* ---------------------------------------------------------------------
   This month
   --------------------------------------------------------------------- */
INSERT INTO #Sink EXEC dbo.sp_RecordTransaction @AdminId, @Bank,   @Salary,    N'INCOME',  35000.00, @D1,  N'Monthly salary';
INSERT INTO #Sink EXEC dbo.sp_RecordTransaction @AdminId, @Cash,   @SalesC,    N'INCOME',   2400.00, @D8,  N'Sold old monitor';
INSERT INTO #Sink EXEC dbo.sp_RecordTransaction @AdminId, @Bank,   @Bills,     N'EXPENSE',  4350.00, @D3,  N'Electricity, water, fiber';
INSERT INTO #Sink EXEC dbo.sp_RecordTransaction @AdminId, @Cash,   @Food,      N'EXPENSE',  1800.00, @D3,  N'Groceries';
INSERT INTO #Sink EXEC dbo.sp_RecordTransaction @AdminId, @Wallet, @Food,      N'EXPENSE',   950.00, @D8,  N'Team lunch';
INSERT INTO #Sink EXEC dbo.sp_RecordTransaction @AdminId, @Wallet, @Travel,    N'EXPENSE',   420.00, @D5,  N'Bus and jeepney fares';
INSERT INTO #Sink EXEC dbo.sp_RecordTransaction @AdminId, @Bank,   @Fun,       N'EXPENSE',   549.00, @D12, N'Streaming subscriptions';
INSERT INTO #Sink EXEC dbo.sp_RecordTransaction @AdminId, @Cash,   @Health,    N'EXPENSE',   760.00, @D15, N'Vitamins and checkup';
INSERT INTO #Sink1 EXEC dbo.sp_TransferFunds    @AdminId, @Bank, @Cash,    3000.00, @D5,  N'ATM withdrawal';
INSERT INTO #Sink1 EXEC dbo.sp_TransferFunds    @AdminId, @Bank, @Savings, 8000.00, @D1,  N'Monthly savings';

/* ---------------------------------------------------------------------
   Budgets for this month: one on track, one near, one over the limit
   --------------------------------------------------------------------- */
DECLARE @M TINYINT = MONTH(@ThisMonth), @Y SMALLINT = YEAR(@ThisMonth);

INSERT INTO #Sink1 EXEC dbo.sp_SetMonthlyBudget @AdminId, @Food,   @M, @Y, 3000.00;  -- 2750 spent: Near Limit
INSERT INTO #Sink1 EXEC dbo.sp_SetMonthlyBudget @AdminId, @Bills,  @M, @Y, 4000.00;  -- 4350 spent: Over Limit
INSERT INTO #Sink1 EXEC dbo.sp_SetMonthlyBudget @AdminId, @Travel, @M, @Y, 2000.00;  -- 420 spent: On Track
INSERT INTO #Sink1 EXEC dbo.sp_SetMonthlyBudget @AdminId, @Shop,   @M, @Y, 2500.00;  -- 0 spent: On Track

DROP TABLE #Id;
DROP TABLE #Sink;
DROP TABLE #Sink1;

PRINT 'Sample data ready. Login: admin@financetracker.local / Admin@123';
GO
