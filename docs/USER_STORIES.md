# User stories traced to the database (USER_STORIES)

Each user story is followed from the screen the Admin uses, through the repository method, to the view or stored procedure, and to the constraint or check in Microsoft SQL Server that enforces the rule. Stories 1 to 5 are the five stories of the product brief. Story 6 covers category upkeep, so every view and procedure appears in this file.

Procedures are explained in [SP_EXPLANATION.md](SP_EXPLANATION.md). Constraints are listed with their full rules in [DDR.md](DDR.md).

## Summary

| Story | Screen | Repository method | View / procedure | Enforced by |
|---|---|---|---|---|
| 1. As an Admin I can register and sign in, so only I see my finances. | Register (`/register`), Login (`/login`) | AuthRepository.RegisterAsync, AuthRepository.GetForLoginAsync | sp_RegisterAdmin, sp_GetAdminForLogin | UQ_Admins_Email, CK_Admins_Email, error 50011; `AdminId` filter on every view and procedure |
| 2. As an Admin I can add my money accounts (Cash, Bank, E-Wallet, Savings) with an opening balance, rename them and archive them. | Accounts (`/accounts`) | AccountRepository.GetActiveAsync, AddAsync, UpdateAsync, ArchiveAsync | vw_AccountSummary, sp_AddAccount, sp_UpdateAccount, sp_ArchiveAccount | CK_Accounts_AccountType, CK_Accounts_Balance, UQ_Accounts_AdminId_Name, DF_Accounts_IsActive, FK_Accounts_Admins; errors 50001, 50005, 50009, 50010, 50013 |
| 3. As an Admin I can record income and expenses with a category, and I cannot spend more than an account holds. | TransactionSheet (from Dashboard and Transactions), Transactions (`/transactions`), CSV export | TransactionRepository.RecordAsync, TransactionRepository.GetAsync | sp_RecordTransaction, vw_TransactionDetails | CK_Transactions_Amount, CK_Transactions_TransactionType, CK_Accounts_Balance, FK_Transactions_Accounts, FK_Transactions_Categories, FK_Transactions_Admins; errors 50001 to 50005, 50012 |
| 4. As an Admin I can move money between my accounts without it counting as income or spending. | TransferSheet (from Dashboard and Transfers), Transfers (`/transfers`) | TransferRepository.TransferAsync, TransferRepository.GetAsync | sp_TransferFunds, vw_TransferHistory | CK_Transfers_DifferentAccounts, CK_Transfers_Amount, CK_Accounts_Balance, FK_Transfers_Accounts_From, FK_Transfers_Accounts_To, FK_Transfers_Admins; errors 50001, 50004, 50005, 50006 |
| 5. As an Admin I can set a monthly limit per expense category and see on the dashboard which budgets are near or over the limit. | Budgets (`/budgets`), Dashboard (`/`) | BudgetRepository.SetAsync, DeleteAsync, GetForMonthAsync; DashboardRepository.GetSummaryAsync | sp_SetMonthlyBudget, sp_DeleteBudget, vw_MonthlyBudgetStatus, sp_GetDashboardSummary | UQ_Budgets_Admin_Cat_Month, CK_Budgets_LimitAmount, CK_Budgets_BudgetMonth, CK_Budgets_BudgetYear, FK_Budgets_Categories, FK_Budgets_Admins; errors 50002, 50005, 50007, 50008 |
| 6. As an Admin I can add and rename income and expense categories. | Categories (`/categories`) | CategoryRepository.GetAllAsync, AddAsync, UpdateAsync | vw_CategoryList, sp_AddCategory, sp_UpdateCategory | UQ_Categories_Name_CategoryType, CK_Categories_CategoryType; errors 50002, 50009, 50012 |

## 1. Register and sign in

**Story.** As an Admin I can register and sign in, so only I see my finances.

| Step | What happens |
|---|---|
| Screen | Register form (full name, email, password). Login form (email, password). Both pages render statically because they set the auth cookie. |
| App | `PasswordHasher` hashes the password with PBKDF2-SHA256. `AuthRepository.RegisterAsync` calls `sp_RegisterAdmin`. On login, `AuthRepository.GetForLoginAsync` calls `sp_GetAdminForLogin`, the app checks the hash, then issues cookie `FinanceTracker.Auth` with the AdminId claim. |
| Database | `sp_RegisterAdmin` trims and lower-cases the email, raises 50011 if it is taken, then inserts. `sp_GetAdminForLogin` returns the hash or no row. |
| Enforced by | `UQ_Admins_Email` (one Admin per email), `CK_Admins_Email` (`Email LIKE N'%_@_%._%'`), `DF_Admins_CreatedAt`. After sign-in, every repository passes the AdminId from the cookie, and every procedure filters by `AdminId`. |
| Error the Admin sees | "An account with this email already exists." (50011). A wrong email or password shows "Email or password is incorrect." |

## 2. Manage accounts

**Story.** As an Admin I can add my money accounts (Cash, Bank, E-Wallet, Savings) with an opening balance, rename them and archive them.

| Step | What happens |
|---|---|
| Screen | Accounts page: list of active accounts with balance and activity; Add, Edit and Archive actions. |
| App | `AccountRepository.GetActiveAsync` reads `vw_AccountSummary`. `AddAsync`, `UpdateAsync` and `ArchiveAsync` call the procedures. |
| Database | `sp_AddAccount` checks the type (50010), the opening balance (50005) and the name (50009), then inserts with `Balance = @OpeningBalance`. `sp_UpdateAccount` changes only the name and type. `sp_ArchiveAccount` sets `IsActive = 0` and refuses when the balance is above 0 (50013). |
| Enforced by | `CK_Accounts_AccountType` (`AccountType IN (N'Cash', N'Bank', N'E-Wallet', N'Savings')`), `CK_Accounts_Balance` (`Balance >= 0`), `UQ_Accounts_AdminId_Name`, `DF_Accounts_Balance`, `DF_Accounts_IsActive`, `FK_Accounts_Admins`. No foreign key cascades, so archived accounts keep their history. |
| Error the Admin sees | "You already have an account with this name. Archived accounts keep their names." (50009). "This account still has money. Transfer the balance to another account before archiving it." (50013). |

## 3. Record income and expenses

**Story.** As an Admin I can record income and expenses with a category, and I cannot spend more than an account holds.

| Step | What happens |
|---|---|
| Screen | TransactionSheet: type (income or expense), account, category, amount, date, note. Opened from the Dashboard and the Transactions page. The Transactions page lists and filters entries and links to the CSV export. |
| App | `TransactionRepository.RecordAsync` calls `sp_RecordTransaction` and gets back the new balance for the toast. `TransactionRepository.GetAsync` reads `vw_TransactionDetails` with parameterized filters. |
| Database | `sp_RecordTransaction` validates the amount (50005) and type (50012), opens a transaction, locks the account row with `UPDLOCK, HOLDLOCK`, checks the account (50001), the category and its type (50002, 50003), blocks an expense above the balance (50004), inserts the entry, updates the balance and commits. Any error rolls everything back. |
| Enforced by | `CK_Transactions_Amount` (`Amount > 0`), `CK_Transactions_TransactionType` (`IN (N'INCOME', N'EXPENSE')`), `CK_Accounts_Balance` (`Balance >= 0`), `FK_Transactions_Accounts`, `FK_Transactions_Categories`, `FK_Transactions_Admins`, `DF_Transactions_TransactionDate`. |
| Error the Admin sees | "Not enough money in this account. Available balance is N." (50004). "The category type does not match the entry type. ..." (50003). |

## 4. Transfer between accounts

**Story.** As an Admin I can move money between my accounts without it counting as income or spending.

| Step | What happens |
|---|---|
| Screen | TransferSheet: from account, to account, amount, date, note. Opened from the Dashboard and the Transfers page. The Transfers page lists transfers by date range. |
| App | `TransferRepository.TransferAsync` calls `sp_TransferFunds`. `TransferRepository.GetAsync` reads `vw_TransferHistory`. |
| Database | `sp_TransferFunds` checks the amount (50005) and that the accounts differ (50006), locks both account rows, checks both accounts are active and the Admin's (50001), checks the source balance (50004), inserts one Transfers row, subtracts from the source, adds to the destination and commits. |
| Why it is not income or spending | Transfers live in their own table. `vw_MonthlyBudgetStatus` and `sp_GetDashboardSummary` read only `Transactions`, so monthly totals and budgets never include transfers. |
| Enforced by | `CK_Transfers_DifferentAccounts` (`FromAccountId <> ToAccountId`), `CK_Transfers_Amount` (`Amount > 0`), `CK_Accounts_Balance`, `FK_Transfers_Accounts_From`, `FK_Transfers_Accounts_To`, `FK_Transfers_Admins`. |
| Error the Admin sees | "Choose two different accounts for a transfer." (50006). "Not enough money in the source account. Available balance is N." (50004). |

## 5. Monthly budgets and dashboard

**Story.** As an Admin I can set a monthly limit per expense category and see on the dashboard which budgets are near or over the limit.

| Step | What happens |
|---|---|
| Screen | Budgets page: month picker, one card per budget with spent, remaining, percent and status; Set and Remove actions. Dashboard: stat cards (total balance, income, expenses, net savings) and budget alerts. |
| App | `BudgetRepository.SetAsync` and `DeleteAsync` call the procedures. `BudgetRepository.GetForMonthAsync` reads `vw_MonthlyBudgetStatus`. `DashboardRepository.GetSummaryAsync` calls `sp_GetDashboardSummary`. |
| Database | `sp_SetMonthlyBudget` checks the limit (50005), month and year (50008), and that the category exists and is EXPENSE (50002, 50007), then updates the existing row or inserts a new one under an `UPDLOCK, HOLDLOCK` lock. `sp_DeleteBudget` deletes only the Admin's own budget (50002). `vw_MonthlyBudgetStatus` computes SpentAmount, RemainingAmount, PercentUsed and BudgetStatus (`Over Limit` at 100%, `Near Limit` at 80%). `sp_GetDashboardSummary` counts near and over budgets for the month. |
| Enforced by | `UQ_Budgets_Admin_Cat_Month` (one limit per Admin, category and month), `CK_Budgets_LimitAmount` (`LimitAmount > 0`), `CK_Budgets_BudgetMonth` (`BETWEEN 1 AND 12`), `CK_Budgets_BudgetYear` (`>= 2020`), `FK_Budgets_Categories`, `FK_Budgets_Admins`. The status is computed in the view, never stored. |
| Error the Admin sees | "Budgets can only be set for expense categories." (50007). "Limit must be greater than zero." (50005). |

## 6. Manage categories

**Story.** As an Admin I can add and rename income and expense categories.

| Step | What happens |
|---|---|
| Screen | Categories page: income and expense lists with usage counts; Add and Edit actions. |
| App | `CategoryRepository.GetAllAsync` reads `vw_CategoryList`. `AddAsync` and `UpdateAsync` call the procedures. |
| Database | `sp_AddCategory` upper-cases and checks the type (50012) and the name (50009). `sp_UpdateCategory` changes only the name and description (50002, 50009); the type is fixed after creation. |
| Enforced by | `UQ_Categories_Name_CategoryType`, `CK_Categories_CategoryType` (`IN (N'INCOME', N'EXPENSE')`). |
| Error the Admin sees | "A category with this name and type already exists." (50009). |
