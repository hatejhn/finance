using FinanceTracker.Models;

namespace FinanceTracker.Data;

// Each repository reads from a SQL Server VIEW and writes through a
// STORED PROCEDURE. No repository runs INSERT/UPDATE/DELETE on a table.
// Business rule failures surface as BusinessRuleException with the
// message written in the stored procedure.

public interface IAuthRepository
{
    /// <summary>EXEC sp_GetAdminForLogin. Null when the email is unknown.</summary>
    Task<AdminLogin?> GetForLoginAsync(string email);

    /// <summary>EXEC sp_RegisterAdmin. Returns the new Admin Id.</summary>
    Task<int> RegisterAsync(string fullName, string email, string passwordHash);
}

public interface IAccountRepository
{
    /// <summary>SELECT FROM vw_AccountSummary.</summary>
    Task<IReadOnlyList<AccountSummary>> GetActiveAsync(int adminId);

    /// <summary>EXEC sp_AddAccount. Returns the new Account Id.</summary>
    Task<int> AddAsync(int adminId, string name, string accountType, decimal openingBalance);

    /// <summary>EXEC sp_UpdateAccount.</summary>
    Task UpdateAsync(int adminId, int accountId, string name, string accountType);

    /// <summary>EXEC sp_ArchiveAccount.</summary>
    Task ArchiveAsync(int adminId, int accountId);
}

public interface ICategoryRepository
{
    /// <summary>SELECT FROM vw_CategoryList.</summary>
    Task<IReadOnlyList<CategoryItem>> GetAllAsync();

    /// <summary>EXEC sp_AddCategory. Returns the new Category Id.</summary>
    Task<int> AddAsync(string name, string categoryType, string? description);

    /// <summary>EXEC sp_UpdateCategory.</summary>
    Task UpdateAsync(int categoryId, string name, string? description);
}

public interface ITransactionRepository
{
    /// <summary>SELECT FROM vw_TransactionDetails, newest first.</summary>
    Task<IReadOnlyList<TransactionDetail>> GetAsync(int adminId, TransactionFilter filter, int? top = null);

    /// <summary>EXEC sp_RecordTransaction.</summary>
    Task<RecordTransactionResult> RecordAsync(int adminId, NewTransaction entry);
}

public interface ITransferRepository
{
    /// <summary>SELECT FROM vw_TransferHistory, newest first.</summary>
    Task<IReadOnlyList<TransferDetail>> GetAsync(int adminId, DateTime? fromDate = null, DateTime? toDate = null, int? top = null);

    /// <summary>EXEC sp_TransferFunds. Returns the new Transfer Id.</summary>
    Task<int> TransferAsync(int adminId, NewTransfer transfer);
}

public interface IBudgetRepository
{
    /// <summary>SELECT FROM vw_MonthlyBudgetStatus for one month.</summary>
    Task<IReadOnlyList<MonthlyBudget>> GetForMonthAsync(int adminId, int month, int year);

    /// <summary>EXEC sp_SetMonthlyBudget (insert or update). Returns the Budget Id.</summary>
    Task<int> SetAsync(int adminId, int categoryId, int month, int year, decimal limitAmount);

    /// <summary>EXEC sp_DeleteBudget.</summary>
    Task DeleteAsync(int adminId, int budgetId);
}

public interface IDashboardRepository
{
    /// <summary>EXEC sp_GetDashboardSummary.</summary>
    Task<DashboardSummary> GetSummaryAsync(int adminId, int month, int year);
}
