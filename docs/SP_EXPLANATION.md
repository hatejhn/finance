# Views and stored procedures explained (SP_EXPLANATION)

This document explains the 5 views and 12 stored procedures in `FinanceTrackerDb` (Microsoft SQL Server 2022): what each one is for, its parameters, what it does step by step, what it returns, which errors it raises, which screen uses it, and an example call. The source is `database/03_views.sql` and `database/04_procedures.sql`. Column types are in [DDR.md](DDR.md); the model is in [LMR.md](LMR.md).

The examples use the sample data from `database/05_seed.sql` (Admin 1 = `admin@financetracker.local`; accounts 1 BDO Payroll, 2 Cash on Hand, 3 GCash, 4 Emergency Fund; categories 1 to 4 are INCOME, 5 to 10 are EXPENSE). The Ids assume a fresh database.

## 1. How the app uses them

- **Reads** go to a view. The repository runs a parameterized `SELECT ... FROM dbo.vw_... WHERE AdminId = @AdminId`. User input is always a parameter, never part of the SQL text.
- **Writes** go to a stored procedure. The repository calls it by name with `CommandType.StoredProcedure`. No C# code runs INSERT, UPDATE or DELETE on a table.
- **Errors.** Every procedure raises rule failures with `THROW` and a number from 50001 to 50013. `SqlErrors.RunAsync` (`Data/BusinessRuleException.cs`) turns numbers 50000 to 50999 into a `BusinessRuleException` that carries the procedure's message. The page catches it and shows the message in an `alert alert--error` box.

```text
Razor page  ->  Repository method  ->  EXEC dbo.sp_... / SELECT FROM dbo.vw_...  ->  tables
            <-  BusinessRuleException(message)  <-  THROW 500xx, 'message', 1
```

### Error numbers

| Number | Meaning |
|---|---|
| 50001 | Account not found, not yours, or archived |
| 50002 | Category not found (sp_DeleteBudget also uses it for "Budget not found.") |
| 50003 | Category type does not match the transaction type |
| 50004 | Not enough balance |
| 50005 | Invalid amount |
| 50006 | Transfer to the same account |
| 50007 | Budget category must be an EXPENSE category |
| 50008 | Invalid month or year |
| 50009 | Duplicate name |
| 50010 | Invalid account type |
| 50011 | Email already registered |
| 50012 | Invalid category type or transaction type |
| 50013 | Account still has money (archive check) |

### Where each object is used

| Object | Repository method | Screen(s) |
|---|---|---|
| vw_AccountSummary | AccountRepository.GetActiveAsync | Accounts, Dashboard, Transactions (account filter), TransactionSheet, TransferSheet |
| vw_TransactionDetails | TransactionRepository.GetAsync | Transactions, Dashboard (recent activity), CSV export `/export/transactions.csv` |
| vw_TransferHistory | TransferRepository.GetAsync | Transfers |
| vw_MonthlyBudgetStatus | BudgetRepository.GetForMonthAsync | Budgets, Dashboard (budget alerts) |
| vw_CategoryList | CategoryRepository.GetAllAsync | Categories, Budgets, Transactions (category filter), TransactionSheet |
| sp_RegisterAdmin | AuthRepository.RegisterAsync | Register |
| sp_GetAdminForLogin | AuthRepository.GetForLoginAsync | Login |
| sp_AddAccount | AccountRepository.AddAsync | Accounts |
| sp_UpdateAccount | AccountRepository.UpdateAsync | Accounts |
| sp_ArchiveAccount | AccountRepository.ArchiveAsync | Accounts |
| sp_AddCategory | CategoryRepository.AddAsync | Categories |
| sp_UpdateCategory | CategoryRepository.UpdateAsync | Categories |
| sp_RecordTransaction | TransactionRepository.RecordAsync | TransactionSheet (opened from Dashboard and Transactions) |
| sp_TransferFunds | TransferRepository.TransferAsync | TransferSheet (opened from Dashboard and Transfers) |
| sp_SetMonthlyBudget | BudgetRepository.SetAsync | Budgets |
| sp_DeleteBudget | BudgetRepository.DeleteAsync | Budgets |
| sp_GetDashboardSummary | DashboardRepository.GetSummaryAsync | Dashboard |

## 2. Views

### 2.1 vw_AccountSummary

**Purpose.** List the active accounts with their balance and how much activity each has.

**How it works.**
1. Start from `Accounts`.
2. LEFT JOIN a subquery that groups `Transactions` by `AccountId`: `COUNT(*)` and `MAX(TransactionDate)`.
3. LEFT JOIN a subquery that stacks `FromAccountId` and `ToAccountId` of `Transfers` with UNION ALL, then groups by account. A transfer counts once for each side.
4. `ISNULL(..., 0)` turns "no rows" into 0.
5. `LastActivityDate` is the later of the two dates. When one is NULL the other is used.
6. `WHERE a.IsActive = 1` hides archived accounts.

**Columns.** AccountId, AdminId, AccountName, AccountType, Balance, CreatedAt, TransactionCount, TransferCount, LastActivityDate.

**Used by.** Accounts page; Dashboard; account pickers in Transactions, TransactionSheet and TransferSheet. sp_GetDashboardSummary also reads it.

```sql
SELECT AccountId, AccountName, AccountType, Balance, TransactionCount, TransferCount, LastActivityDate
FROM dbo.vw_AccountSummary
WHERE AdminId = 1
ORDER BY AccountType, AccountName;
```

### 2.2 vw_TransactionDetails

**Purpose.** One readable row per income or expense entry, with names instead of Ids.

**How it works.**
1. Start from `Transactions`.
2. INNER JOIN `Accounts`, `Categories` and `Admins` to get `AccountName`, `AccountType`, `AccountIsActive`, `CategoryName`, `AdminName`.
3. `SignedAmount = CASE WHEN TransactionType = N'INCOME' THEN Amount ELSE -Amount END`, so the app can total rows directly.
4. `TransactionMonth` and `TransactionYear` come from `MONTH()` and `YEAR()` of the date.
5. No IsActive filter: entries on archived accounts still appear in history.

**Columns.** TransactionId, AdminId, AdminName, AccountId, AccountName, AccountType, AccountIsActive, CategoryId, CategoryName, TransactionType, Amount, SignedAmount, TransactionDate, TransactionMonth, TransactionYear, Notes, CreatedAt.

**Used by.** Transactions page (with date, account, category, type and text filters), Dashboard recent activity, CSV export.

```sql
SELECT TOP (10) TransactionDate, AccountName, CategoryName, TransactionType, SignedAmount, Notes
FROM dbo.vw_TransactionDetails
WHERE AdminId = 1 AND TransactionDate >= DATEFROMPARTS(YEAR(GETDATE()), MONTH(GETDATE()), 1)
ORDER BY TransactionDate DESC, TransactionId DESC;
```

### 2.3 vw_TransferHistory

**Purpose.** One row per transfer, with both account names.

**How it works.**
1. Start from `Transfers`.
2. INNER JOIN `Accounts` twice: alias `fa` on `FromAccountId` and alias `ta` on `ToAccountId`.
3. INNER JOIN `Admins` for `AdminName`.

**Columns.** TransferId, AdminId, AdminName, FromAccountId, FromAccountName, FromAccountType, ToAccountId, ToAccountName, ToAccountType, Amount, TransferDate, Notes, CreatedAt.

**Used by.** Transfers page (date range filter).

```sql
SELECT TransferDate, FromAccountName, ToAccountName, Amount, Notes
FROM dbo.vw_TransferHistory
WHERE AdminId = 1
ORDER BY TransferDate DESC, TransferId DESC;
```

### 2.4 vw_MonthlyBudgetStatus

**Purpose.** Show each budget against what was spent in that month.

**How it works.**
1. Start from `Budgets`, INNER JOIN `Categories` for the name.
2. LEFT JOIN a subquery over `Transactions` with `WHERE TransactionType = N'EXPENSE'`, grouped by AdminId, CategoryId, `YEAR(TransactionDate)` and `MONTH(TransactionDate)`, giving `SpentAmount`.
3. The join matches on the same Admin, category, year and month. A month with no spending gives `SpentAmount = 0`.
4. `RemainingAmount = LimitAmount - SpentAmount` (negative when over).
5. `PercentUsed = CAST(ROUND(SpentAmount * 100.0 / LimitAmount, 2) AS DECIMAL(9,2))`. `CK_Budgets_LimitAmount` (> 0) means this never divides by zero.
6. `BudgetStatus`: `Over Limit` when spent >= limit; `Near Limit` when spent >= 80% of the limit; otherwise `On Track`.

Transfers are not in this view, so moving money between accounts never counts as spending.

**Columns.** BudgetId, AdminId, CategoryId, CategoryName, BudgetMonth, BudgetYear, LimitAmount, SpentAmount, RemainingAmount, PercentUsed, BudgetStatus, CreatedAt.

**Used by.** Budgets page, Dashboard budget alerts, sp_GetDashboardSummary.

```sql
SELECT CategoryName, LimitAmount, SpentAmount, RemainingAmount, PercentUsed, BudgetStatus
FROM dbo.vw_MonthlyBudgetStatus
WHERE AdminId = 1 AND BudgetMonth = MONTH(GETDATE()) AND BudgetYear = YEAR(GETDATE())
ORDER BY PercentUsed DESC, CategoryName;
```

With the seed data this month: Bills 4,350 of 4,000 (Over Limit), Food 2,750 of 3,000 (Near Limit), Travel 420 of 2,000 and Shopping 0 of 2,500 (On Track).

### 2.5 vw_CategoryList

**Purpose.** List all categories with how many entries use each one.

**How it works.**
1. Start from `Categories`.
2. LEFT JOIN a count of `Transactions` grouped by `CategoryId`.
3. `ISNULL(UsageCount, 0)` for unused categories.

Categories are shared, so this view has no AdminId and `UsageCount` counts entries of all Admins.

**Columns.** CategoryId, CategoryName, CategoryType, Description, UsageCount.

**Used by.** Categories page; category pickers in Budgets, Transactions and TransactionSheet.

```sql
SELECT CategoryId, CategoryName, CategoryType, Description, UsageCount
FROM dbo.vw_CategoryList
ORDER BY CategoryType DESC, CategoryName;
```

## 3. Stored procedures: Admins

### 3.1 sp_RegisterAdmin

**Purpose.** Create a new Admin. The app hashes the password (PBKDF2-SHA256, `Services/PasswordHasher.cs`) before calling.

| Parameter | Type | Default |
|---|---|---|
| @FullName | NVARCHAR(100) | required |
| @Email | NVARCHAR(150) | required |
| @PasswordHash | NVARCHAR(256) | required |

**Steps.**
1. Trim the name; trim the email and make it lower case.
2. If an Admin already has this email, `THROW 50011`.
3. INSERT into `Admins` (CreatedAt comes from DF_Admins_CreatedAt).
4. Return the new Id.

**Returns.** One row: `AdminId` (INT).

**Errors.** 50011 "An account with this email already exists." `CK_Admins_Email` rejects an email without the `x@y.z` shape (error 547, shown as a data-rule message). `UQ_Admins_Email` is the last guard if two registrations race (error 2627).

**Called by.** Register page.

```sql
EXEC dbo.sp_RegisterAdmin
     @FullName = N'Ana Reyes',
     @Email = N'  Ana.Reyes@Example.com ',
     @PasswordHash = N'PBKDF2-SHA256$100000$<salt>$<hash>';
-- AdminId = 2, Email stored as ana.reyes@example.com
```

### 3.2 sp_GetAdminForLogin

**Purpose.** Return the stored hash for an email so the app can check the password. The password itself never reaches SQL Server.

| Parameter | Type | Default |
|---|---|---|
| @Email | NVARCHAR(150) | required |

**Steps.**
1. Trim and lower-case the email.
2. SELECT the matching row from `Admins`.

This is the only read that uses a table instead of a view, because no view exposes `PasswordHash`.

**Returns.** One row `AdminId, FullName, Email, PasswordHash`, or no row when the email is unknown. The Login page shows the same message for an unknown email and a wrong password.

**Errors.** None.

**Called by.** Login page.

```sql
EXEC dbo.sp_GetAdminForLogin @Email = N'ADMIN@financetracker.local';
-- 1 | Demo Admin | admin@financetracker.local | PBKDF2-SHA256$100000$...
```

## 4. Stored procedures: Accounts

### 4.1 sp_AddAccount

**Purpose.** Add a money source with an optional opening balance.

| Parameter | Type | Default |
|---|---|---|
| @AdminId | INT | required |
| @Name | NVARCHAR(100) | required |
| @AccountType | NVARCHAR(20) | required |
| @OpeningBalance | DECIMAL(18,2) | 0 |

**Steps.**
1. Trim the name.
2. If the type is not `Cash`, `Bank`, `E-Wallet` or `Savings`, `THROW 50010`.
3. If the opening balance is below 0, `THROW 50005`. NULL is treated as 0.
4. If this Admin already has an account with this name (archived ones included), `THROW 50009`.
5. INSERT with `Balance = ISNULL(@OpeningBalance, 0)`. This is the only place a balance is set without an entry.
6. Return the new Id.

**Returns.** One row: `AccountId` (INT).

**Errors.** 50010 "Account type must be Cash, Bank, E-Wallet or Savings." 50005 "Opening balance cannot be negative." 50009 "You already have an account with this name. Archived accounts keep their names."

**Called by.** Accounts page (Add account sheet).

```sql
EXEC dbo.sp_AddAccount @AdminId = 1, @Name = N'Maya', @AccountType = N'E-Wallet', @OpeningBalance = 250.00;
-- AccountId = 5
```

### 4.2 sp_UpdateAccount

**Purpose.** Rename an active account or change its type. The balance cannot be edited here.

| Parameter | Type | Default |
|---|---|---|
| @AdminId | INT | required |
| @AccountId | INT | required |
| @Name | NVARCHAR(100) | required |
| @AccountType | NVARCHAR(20) | required |

**Steps.**
1. Trim the name.
2. If the account does not exist, belongs to another Admin, or is archived, `THROW 50001`.
3. If the type is not one of the four, `THROW 50010`.
4. If another account of this Admin has the new name, `THROW 50009`.
5. UPDATE Name and AccountType.

**Returns.** Nothing.

**Errors.** 50001 "Account not found or already archived." 50010 (as above). 50009 "You already have an account with this name."

**Called by.** Accounts page (Edit account sheet).

```sql
EXEC dbo.sp_UpdateAccount @AdminId = 1, @AccountId = 3, @Name = N'GCash Wallet', @AccountType = N'E-Wallet';
```

### 4.3 sp_ArchiveAccount

**Purpose.** Soft delete: set `IsActive = 0` so history stays intact.

| Parameter | Type | Default |
|---|---|---|
| @AdminId | INT | required |
| @AccountId | INT | required |

**Steps.**
1. Read the balance of the account if it is active and belongs to this Admin.
2. If no row was found, `THROW 50001`.
3. If the balance is above 0, `THROW 50013`. Money must be transferred out first.
4. UPDATE `IsActive = 0`.

**Returns.** Nothing.

**Errors.** 50001 "Account not found or already archived." 50013 "This account still has money. Transfer the balance to another account before archiving it."

**Called by.** Accounts page (Archive, after a confirm dialog).

```sql
EXEC dbo.sp_ArchiveAccount @AdminId = 1, @AccountId = 3;
-- Msg 50013: This account still has money. Transfer the balance to another account before archiving it.
```

## 5. Stored procedures: Categories

### 5.1 sp_AddCategory

**Purpose.** Add an INCOME or EXPENSE category to the shared list.

| Parameter | Type | Default |
|---|---|---|
| @Name | NVARCHAR(50) | required |
| @CategoryType | NVARCHAR(10) | required |
| @Description | NVARCHAR(200) | NULL |

**Steps.**
1. Trim the name; trim and upper-case the type.
2. If the type is not `INCOME` or `EXPENSE`, `THROW 50012`.
3. If the same name and type already exist, `THROW 50009`.
4. INSERT; a blank description is stored as NULL.
5. Return the new Id.

**Returns.** One row: `CategoryId` (INT).

**Errors.** 50012 "Category type must be INCOME or EXPENSE." 50009 "A category with this name and type already exists."

**Called by.** Categories page.

```sql
EXEC dbo.sp_AddCategory @Name = N'Rent', @CategoryType = N'expense', @Description = N'Office or house rent';
-- CategoryId = 11, CategoryType stored as EXPENSE
```

### 5.2 sp_UpdateCategory

**Purpose.** Change a category's name or description. The type cannot change, so old entries keep their meaning.

| Parameter | Type | Default |
|---|---|---|
| @CategoryId | INT | required |
| @Name | NVARCHAR(50) | required |
| @Description | NVARCHAR(200) | NULL |

**Steps.**
1. Trim the name. Read the category's current type.
2. If the category does not exist, `THROW 50002`.
3. If another category has the same name and type, `THROW 50009`.
4. UPDATE Name and Description (blank becomes NULL).

**Returns.** Nothing.

**Errors.** 50002 "Category not found." 50009 "A category with this name and type already exists."

**Called by.** Categories page.

```sql
EXEC dbo.sp_UpdateCategory @CategoryId = 5, @Name = N'Food and drinks', @Description = NULL;
```

## 6. Stored procedures: Transactions

### 6.1 sp_RecordTransaction

**Purpose.** Record one income or expense entry and change the account balance in the same database transaction.

| Parameter | Type | Default |
|---|---|---|
| @AdminId | INT | required |
| @AccountId | INT | required |
| @CategoryId | INT | required |
| @TransactionType | NVARCHAR(10) | required |
| @Amount | DECIMAL(18,2) | required |
| @TransactionDate | DATE | NULL (today) |
| @Notes | NVARCHAR(250) | NULL |

**Steps.**
1. `SET XACT_ABORT ON`; trim and upper-case the type.
2. If the amount is NULL or not above 0, `THROW 50005`.
3. If the type is not `INCOME` or `EXPENSE`, `THROW 50012`.
4. `BEGIN TRANSACTION`.
5. Read the balance `WITH (UPDLOCK, HOLDLOCK)` where the account Id matches, belongs to this Admin and is active. The lock makes a second save on the same account wait until this one commits, so two expenses cannot both pass the balance check.
6. If no row, `THROW 50001`.
7. Read the category type. If the category does not exist, `THROW 50002`. If its type differs from the entry type, `THROW 50003`.
8. If it is an EXPENSE and the amount is above the balance, `THROW 50004` with the available balance in the message.
9. INSERT into `Transactions` (date defaults to today; blank notes become NULL).
10. UPDATE `Accounts.Balance`: add for INCOME, subtract for EXPENSE.
11. `COMMIT TRANSACTION` and return the new Id and balance.
12. `CATCH`: if a transaction is open, `ROLLBACK`, then `THROW` the original error to the app.

**Returns.** One row: `TransactionId` (INT), `NewBalance` (DECIMAL(18,2)).

**Errors.** 50005 "Amount must be greater than zero." 50012 "Transaction type must be INCOME or EXPENSE." 50001 "The selected account was not found or is archived." 50002 "The selected category was not found." 50003 "The category type does not match the entry type. Pick an income category for income and an expense category for expenses." 50004 "Not enough money in this account. Available balance is N." `CK_Accounts_Balance` and `CK_Transactions_Amount` are the last guards.

**Called by.** TransactionSheet, opened from the Dashboard and the Transactions page.

```sql
-- Cash on Hand (Id 2) expense for Food (Id 5)
EXEC dbo.sp_RecordTransaction
     @AdminId = 1, @AccountId = 2, @CategoryId = 5,
     @TransactionType = N'EXPENSE', @Amount = 320.00,
     @TransactionDate = NULL, @Notes = N'Lunch';
-- TransactionId | NewBalance

-- Too large: nothing is saved
EXEC dbo.sp_RecordTransaction @AdminId = 1, @AccountId = 2, @CategoryId = 5,
     @TransactionType = N'EXPENSE', @Amount = 999999.00;
-- Msg 50004: Not enough money in this account. Available balance is ...
```

## 7. Stored procedures: Transfers

### 7.1 sp_TransferFunds

**Purpose.** Move money from one account to another of the same Admin as one all-or-nothing step. Transfers are not income or spending.

| Parameter | Type | Default |
|---|---|---|
| @AdminId | INT | required |
| @FromAccountId | INT | required |
| @ToAccountId | INT | required |
| @Amount | DECIMAL(18,2) | required |
| @TransferDate | DATE | NULL (today) |
| @Notes | NVARCHAR(250) | NULL |

**Steps.**
1. `SET XACT_ABORT ON`.
2. If the amount is NULL or not above 0, `THROW 50005`.
3. If either account Id is NULL, `THROW 50001` ("Choose both a source and a destination account."). If From and To are the same, `THROW 50006`.
4. `BEGIN TRANSACTION`.
5. Lock the two account rows one at a time with `WITH (UPDLOCK, HOLDLOCK)`, lowest Id first. A transfer A→B and a transfer B→A running at the same moment then lock in the same order, so one waits for the other instead of deadlocking.
6. Read the source balance (active, this Admin) and check the destination exists (active, this Admin).
7. If the source is missing, `THROW 50001` (source message). If the destination is missing, `THROW 50001` (destination message).
8. If the amount is above the source balance, `THROW 50004`.
9. INSERT into `Transfers`.
10. Subtract from the source, add to the destination.
11. `COMMIT` and return the new Id. `CATCH` rolls back and re-throws.

**Returns.** One row: `TransferId` (INT).

**Errors.** 50005 "Amount must be greater than zero." 50001 "Choose both a source and a destination account." 50006 "Choose two different accounts for a transfer." 50001 "The source account was not found or is archived." / "The destination account was not found or is archived." 50004 "Not enough money in the source account. Available balance is N." `CK_Transfers_DifferentAccounts`, `CK_Transfers_Amount` and `CK_Accounts_Balance` are the last guards.

**Called by.** TransferSheet, opened from the Dashboard and the Transfers page.

```sql
EXEC dbo.sp_TransferFunds @AdminId = 1, @FromAccountId = 1, @ToAccountId = 3,
     @Amount = 500.00, @TransferDate = NULL, @Notes = N'Top up GCash';
-- TransferId = 4
```

## 8. Stored procedures: Budgets

### 8.1 sp_SetMonthlyBudget

**Purpose.** Add a monthly limit for an expense category, or change it if one already exists for that Admin, category, month and year (upsert).

| Parameter | Type | Default |
|---|---|---|
| @AdminId | INT | required |
| @CategoryId | INT | required |
| @BudgetMonth | TINYINT | required |
| @BudgetYear | SMALLINT | required |
| @LimitAmount | DECIMAL(18,2) | required |

**Steps.**
1. `SET XACT_ABORT ON`.
2. If the limit is NULL or not above 0, `THROW 50005`.
3. If the month is not 1 to 12 or the year is before 2020, `THROW 50008`.
4. Read the category type. Missing category: `THROW 50002`. Not EXPENSE: `THROW 50007`.
5. `BEGIN TRANSACTION`. Look for an existing budget `WITH (UPDLOCK, HOLDLOCK)`, so two saves at the same time cannot both insert.
6. If found, UPDATE `LimitAmount`; otherwise INSERT a new row.
7. `COMMIT` and return the Budget Id. `CATCH` rolls back and re-throws.

**Returns.** One row: `BudgetId` (INT).

**Errors.** 50005 "Limit must be greater than zero." 50008 "Choose a month from 1 to 12 and a year from 2020 onward." 50002 "The selected category was not found." 50007 "Budgets can only be set for expense categories." `UQ_Budgets_Admin_Cat_Month` is the last guard against duplicates.

**Called by.** Budgets page (Set budget sheet).

```sql
DECLARE @m TINYINT = MONTH(GETDATE()), @y SMALLINT = YEAR(GETDATE());
EXEC dbo.sp_SetMonthlyBudget @AdminId = 1, @CategoryId = 5, @BudgetMonth = @m, @BudgetYear = @y, @LimitAmount = 3500.00;
-- Same BudgetId as before; the Food limit changes from 3,000 to 3,500
```

### 8.2 sp_DeleteBudget

**Purpose.** Remove a monthly limit. Budgets hold no history, so this is a hard delete.

| Parameter | Type | Default |
|---|---|---|
| @AdminId | INT | required |
| @BudgetId | INT | required |

**Steps.**
1. DELETE the row where the Id matches and it belongs to this Admin.
2. If no row was deleted, `THROW 50002`.

**Returns.** Nothing.

**Errors.** 50002 "Budget not found."

**Called by.** Budgets page (Remove, after a confirm dialog).

```sql
EXEC dbo.sp_DeleteBudget @AdminId = 1, @BudgetId = 4;
```

## 9. Stored procedures: Dashboard

### 9.1 sp_GetDashboardSummary

**Purpose.** One row of summary numbers for a month.

| Parameter | Type | Default |
|---|---|---|
| @AdminId | INT | required |
| @Month | TINYINT | NULL (current month) |
| @Year | SMALLINT | NULL (current year) |

**Steps.**
1. Default the month and year to today's.
2. Work out the first day of the month and the first day of the next month.
3. From `vw_AccountSummary`: total balance and number of active accounts.
4. From `Transactions`: income and expense totals with `TransactionDate >= @MonthStart AND TransactionDate < @NextMonth`. A date range (not `MONTH()`/`YEAR()`) lets SQL Server use `IX_Transactions_Admin_Date`.
5. From `vw_MonthlyBudgetStatus`: count budgets that are Near Limit and Over Limit.
6. Return one row. Transfers are not part of income or expenses.

**Returns.** One row: `TotalBalance`, `ActiveAccounts`, `MonthlyIncome`, `MonthlyExpenses`, `NetSavings` (income minus expenses), `BudgetsNearLimit`, `BudgetsOverLimit`, `SummaryMonth`, `SummaryYear`.

**Errors.** None of its own.

**Called by.** Dashboard (stat cards).

```sql
EXEC dbo.sp_GetDashboardSummary @AdminId = 1;            -- current month
EXEC dbo.sp_GetDashboardSummary @AdminId = 1, @Month = 1, @Year = 2026;
```

With the seed data, the current month has income 37,400.00 (35,000 salary + 2,400 sales), expenses 8,829.00, net savings 28,571.00, 1 budget near the limit (Food) and 1 over (Bills).
