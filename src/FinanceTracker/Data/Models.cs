namespace FinanceTracker.Models;

// Read models. Property names match the column names returned by the
// SQL Server views and stored procedures, so Dapper maps them directly.

public static class AccountTypes
{
    public const string Cash = "Cash";
    public const string Bank = "Bank";
    public const string EWallet = "E-Wallet";
    public const string Savings = "Savings";
    public static readonly string[] All = [Cash, Bank, EWallet, Savings];
}

public static class EntryTypes
{
    public const string Income = "INCOME";
    public const string Expense = "EXPENSE";
}

public static class BudgetStatuses
{
    public const string OnTrack = "On Track";
    public const string NearLimit = "Near Limit";
    public const string OverLimit = "Over Limit";
}

/// <summary>Row from sp_GetAdminForLogin.</summary>
public sealed class AdminLogin
{
    public int AdminId { get; set; }
    public string FullName { get; set; } = "";
    public string Email { get; set; } = "";
    public string PasswordHash { get; set; } = "";
}

/// <summary>Row from vw_AccountSummary (active accounts only).</summary>
public sealed class AccountSummary
{
    public int AccountId { get; set; }
    public int AdminId { get; set; }
    public string AccountName { get; set; } = "";
    public string AccountType { get; set; } = "";
    public decimal Balance { get; set; }
    public DateTime CreatedAt { get; set; }
    public int TransactionCount { get; set; }
    public int TransferCount { get; set; }
    public DateTime? LastActivityDate { get; set; }
}

/// <summary>Row from vw_CategoryList.</summary>
public sealed class CategoryItem
{
    public int CategoryId { get; set; }
    public string CategoryName { get; set; } = "";
    public string CategoryType { get; set; } = "";
    public string? Description { get; set; }
    public int UsageCount { get; set; }
}

/// <summary>Row from vw_TransactionDetails.</summary>
public sealed class TransactionDetail
{
    public int TransactionId { get; set; }
    public int AdminId { get; set; }
    public string AdminName { get; set; } = "";
    public int AccountId { get; set; }
    public string AccountName { get; set; } = "";
    public string AccountType { get; set; } = "";
    public bool AccountIsActive { get; set; }
    public int CategoryId { get; set; }
    public string CategoryName { get; set; } = "";
    public string TransactionType { get; set; } = "";
    public decimal Amount { get; set; }
    public decimal SignedAmount { get; set; }
    public DateTime TransactionDate { get; set; }
    public int TransactionMonth { get; set; }
    public int TransactionYear { get; set; }
    public string? Notes { get; set; }
    public DateTime CreatedAt { get; set; }
}

/// <summary>Row from vw_TransferHistory.</summary>
public sealed class TransferDetail
{
    public int TransferId { get; set; }
    public int AdminId { get; set; }
    public string AdminName { get; set; } = "";
    public int FromAccountId { get; set; }
    public string FromAccountName { get; set; } = "";
    public string FromAccountType { get; set; } = "";
    public int ToAccountId { get; set; }
    public string ToAccountName { get; set; } = "";
    public string ToAccountType { get; set; } = "";
    public decimal Amount { get; set; }
    public DateTime TransferDate { get; set; }
    public string? Notes { get; set; }
    public DateTime CreatedAt { get; set; }
}

/// <summary>Row from vw_MonthlyBudgetStatus.</summary>
public sealed class MonthlyBudget
{
    public int BudgetId { get; set; }
    public int AdminId { get; set; }
    public int CategoryId { get; set; }
    public string CategoryName { get; set; } = "";
    public int BudgetMonth { get; set; }
    public int BudgetYear { get; set; }
    public decimal LimitAmount { get; set; }
    public decimal SpentAmount { get; set; }
    public decimal RemainingAmount { get; set; }
    public decimal PercentUsed { get; set; }
    public string BudgetStatus { get; set; } = "";
    public DateTime CreatedAt { get; set; }
}

/// <summary>Row from sp_GetDashboardSummary.</summary>
public sealed class DashboardSummary
{
    public decimal TotalBalance { get; set; }
    public int ActiveAccounts { get; set; }
    public decimal MonthlyIncome { get; set; }
    public decimal MonthlyExpenses { get; set; }
    public decimal NetSavings { get; set; }
    public int BudgetsNearLimit { get; set; }
    public int BudgetsOverLimit { get; set; }
    public int SummaryMonth { get; set; }
    public int SummaryYear { get; set; }
}

/// <summary>Result of sp_RecordTransaction.</summary>
public sealed class RecordTransactionResult
{
    public int TransactionId { get; set; }
    public decimal NewBalance { get; set; }
}

// Write requests (parameters for the stored procedures).

public sealed record NewTransaction(
    int AccountId,
    int CategoryId,
    string TransactionType,
    decimal Amount,
    DateTime TransactionDate,
    string? Notes);

public sealed record NewTransfer(
    int FromAccountId,
    int ToAccountId,
    decimal Amount,
    DateTime TransferDate,
    string? Notes);

/// <summary>Filters for the transaction history. Null means "any".</summary>
public sealed class TransactionFilter
{
    public DateTime? FromDate { get; set; }
    public DateTime? ToDate { get; set; }
    public int? AccountId { get; set; }
    public int? CategoryId { get; set; }
    public string? TransactionType { get; set; }
    public string? Search { get; set; }
}
