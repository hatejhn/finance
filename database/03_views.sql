/* =====================================================================
   Finance Tracker - Script 03: Views (read side)
   ---------------------------------------------------------------------
   The Blazor app never queries tables directly. Every page reads from
   one of these views, always filtered by AdminId so each Admin only
   sees their own data.
   ===================================================================== */
USE FinanceTrackerDb;
GO

/* ---------------------------------------------------------------------
   vw_AccountSummary
   Active accounts with live balance, number of income/expense entries,
   number of transfers in or out, and the date of the last activity.
   --------------------------------------------------------------------- */
CREATE OR ALTER VIEW dbo.vw_AccountSummary
AS
SELECT
    a.Id                                   AS AccountId,
    a.AdminId,
    a.Name                                 AS AccountName,
    a.AccountType,
    a.Balance,
    a.CreatedAt,
    ISNULL(t.TransactionCount, 0)          AS TransactionCount,
    ISNULL(tf.TransferCount, 0)            AS TransferCount,
    -- Latest of the last transaction date and the last transfer date
    CASE
        WHEN t.LastTransactionDate IS NULL THEN tf.LastTransferDate
        WHEN tf.LastTransferDate IS NULL   THEN t.LastTransactionDate
        WHEN t.LastTransactionDate >= tf.LastTransferDate THEN t.LastTransactionDate
        ELSE tf.LastTransferDate
    END                                    AS LastActivityDate
FROM dbo.Accounts AS a
LEFT JOIN
(
    SELECT AccountId,
           COUNT(*)             AS TransactionCount,
           MAX(TransactionDate) AS LastTransactionDate
    FROM dbo.Transactions
    GROUP BY AccountId
) AS t ON t.AccountId = a.Id
LEFT JOIN
(
    -- A transfer touches two accounts, so count it once for each side
    SELECT AccountId,
           COUNT(*)          AS TransferCount,
           MAX(TransferDate) AS LastTransferDate
    FROM
    (
        SELECT FromAccountId AS AccountId, TransferDate FROM dbo.Transfers
        UNION ALL
        SELECT ToAccountId   AS AccountId, TransferDate FROM dbo.Transfers
    ) AS sides
    GROUP BY AccountId
) AS tf ON tf.AccountId = a.Id
WHERE a.IsActive = 1;
GO

/* ---------------------------------------------------------------------
   vw_TransactionDetails
   One readable history row per income or expense entry.
   SignedAmount is positive for income and negative for expenses so
   the app can show and total entries without extra logic.
   --------------------------------------------------------------------- */
CREATE OR ALTER VIEW dbo.vw_TransactionDetails
AS
SELECT
    t.Id                                   AS TransactionId,
    t.AdminId,
    ad.FullName                            AS AdminName,
    t.AccountId,
    a.Name                                 AS AccountName,
    a.AccountType,
    a.IsActive                             AS AccountIsActive,
    t.CategoryId,
    c.Name                                 AS CategoryName,
    t.TransactionType,
    t.Amount,
    CASE WHEN t.TransactionType = N'INCOME' THEN t.Amount ELSE -t.Amount END AS SignedAmount,
    t.TransactionDate,
    MONTH(t.TransactionDate)               AS TransactionMonth,
    YEAR(t.TransactionDate)                AS TransactionYear,
    t.Notes,
    t.CreatedAt
FROM dbo.Transactions AS t
INNER JOIN dbo.Accounts   AS a  ON a.Id  = t.AccountId
INNER JOIN dbo.Categories AS c  ON c.Id  = t.CategoryId
INNER JOIN dbo.Admins     AS ad ON ad.Id = t.AdminId;
GO

/* ---------------------------------------------------------------------
   vw_TransferHistory
   Joins Transfers to Accounts twice (source and destination).
   --------------------------------------------------------------------- */
CREATE OR ALTER VIEW dbo.vw_TransferHistory
AS
SELECT
    tr.Id                                  AS TransferId,
    tr.AdminId,
    ad.FullName                            AS AdminName,
    tr.FromAccountId,
    fa.Name                                AS FromAccountName,
    fa.AccountType                         AS FromAccountType,
    tr.ToAccountId,
    ta.Name                                AS ToAccountName,
    ta.AccountType                         AS ToAccountType,
    tr.Amount,
    tr.TransferDate,
    tr.Notes,
    tr.CreatedAt
FROM dbo.Transfers AS tr
INNER JOIN dbo.Accounts AS fa ON fa.Id = tr.FromAccountId
INNER JOIN dbo.Accounts AS ta ON ta.Id = tr.ToAccountId
INNER JOIN dbo.Admins   AS ad ON ad.Id = tr.AdminId;
GO

/* ---------------------------------------------------------------------
   vw_MonthlyBudgetStatus
   Each budget with the amount spent in that month, the remaining
   amount, percent used, and a status label:
       'Over Limit'  spent >= 100% of the limit
       'Near Limit'  spent >= 80% of the limit
       'On Track'    otherwise
   --------------------------------------------------------------------- */
CREATE OR ALTER VIEW dbo.vw_MonthlyBudgetStatus
AS
SELECT
    b.Id                                              AS BudgetId,
    b.AdminId,
    b.CategoryId,
    c.Name                                            AS CategoryName,
    b.BudgetMonth,
    b.BudgetYear,
    b.LimitAmount,
    ISNULL(s.SpentAmount, 0)                          AS SpentAmount,
    b.LimitAmount - ISNULL(s.SpentAmount, 0)          AS RemainingAmount,
    CAST(ROUND(ISNULL(s.SpentAmount, 0) * 100.0 / b.LimitAmount, 2) AS DECIMAL(9,2)) AS PercentUsed,
    CASE
        WHEN ISNULL(s.SpentAmount, 0) >= b.LimitAmount        THEN N'Over Limit'
        WHEN ISNULL(s.SpentAmount, 0) >= b.LimitAmount * 0.80 THEN N'Near Limit'
        ELSE N'On Track'
    END                                               AS BudgetStatus,
    b.CreatedAt
FROM dbo.Budgets AS b
INNER JOIN dbo.Categories AS c ON c.Id = b.CategoryId
LEFT JOIN
(
    -- Monthly expense totals per Admin and Category
    SELECT AdminId,
           CategoryId,
           YEAR(TransactionDate)  AS SpendYear,
           MONTH(TransactionDate) AS SpendMonth,
           SUM(Amount)            AS SpentAmount
    FROM dbo.Transactions
    WHERE TransactionType = N'EXPENSE'
    GROUP BY AdminId, CategoryId, YEAR(TransactionDate), MONTH(TransactionDate)
) AS s
    ON  s.AdminId    = b.AdminId
    AND s.CategoryId = b.CategoryId
    AND s.SpendYear  = b.BudgetYear
    AND s.SpendMonth = b.BudgetMonth;
GO

/* ---------------------------------------------------------------------
   vw_CategoryList
   Categories with how many entries use them, for the Categories page.
   --------------------------------------------------------------------- */
CREATE OR ALTER VIEW dbo.vw_CategoryList
AS
SELECT
    c.Id                          AS CategoryId,
    c.Name                        AS CategoryName,
    c.CategoryType,
    c.Description,
    ISNULL(t.UsageCount, 0)       AS UsageCount
FROM dbo.Categories AS c
LEFT JOIN
(
    SELECT CategoryId, COUNT(*) AS UsageCount
    FROM dbo.Transactions
    GROUP BY CategoryId
) AS t ON t.CategoryId = c.Id;
GO
