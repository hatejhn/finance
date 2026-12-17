using System.Data;
using System.Text;
using Dapper;
using FinanceTracker.Models;
using Microsoft.Data.SqlClient;

namespace FinanceTracker.Data;

/// <summary>Creates SQL Server connections from the "FinanceTrackerDb" connection string.</summary>
public sealed class SqlConnectionFactory(IConfiguration configuration)
{
    private readonly string _connectionString =
        configuration.GetConnectionString("FinanceTrackerDb")
        ?? throw new InvalidOperationException("Connection string 'FinanceTrackerDb' is missing.");

    public SqlConnection Create() => new(_connectionString);
}

public sealed class AuthRepository(SqlConnectionFactory db, ILogger<AuthRepository> logger) : IAuthRepository
{
    public Task<AdminLogin?> GetForLoginAsync(string email) => SqlErrors.RunAsync(async () =>
    {
        await using var cn = db.Create();
        return await cn.QuerySingleOrDefaultAsync<AdminLogin>(
            "dbo.sp_GetAdminForLogin", new { Email = email }, commandType: CommandType.StoredProcedure);
    }, logger);

    public Task<int> RegisterAsync(string fullName, string email, string passwordHash) => SqlErrors.RunAsync(async () =>
    {
        await using var cn = db.Create();
        return await cn.ExecuteScalarAsync<int>(
            "dbo.sp_RegisterAdmin",
            new { FullName = fullName, Email = email, PasswordHash = passwordHash },
            commandType: CommandType.StoredProcedure);
    }, logger);
}

public sealed class AccountRepository(SqlConnectionFactory db, ILogger<AccountRepository> logger) : IAccountRepository
{
    public Task<IReadOnlyList<AccountSummary>> GetActiveAsync(int adminId) => SqlErrors.RunAsync(async () =>
    {
        await using var cn = db.Create();
        var rows = await cn.QueryAsync<AccountSummary>(
            """
            SELECT AccountId, AdminId, AccountName, AccountType, Balance, CreatedAt,
                   TransactionCount, TransferCount, LastActivityDate
            FROM dbo.vw_AccountSummary
            WHERE AdminId = @AdminId
            ORDER BY AccountType, AccountName
            """,
            new { AdminId = adminId });
        return (IReadOnlyList<AccountSummary>)rows.AsList();
    }, logger);

    public Task<int> AddAsync(int adminId, string name, string accountType, decimal openingBalance) => SqlErrors.RunAsync(async () =>
    {
        await using var cn = db.Create();
        return await cn.ExecuteScalarAsync<int>(
            "dbo.sp_AddAccount",
            new { AdminId = adminId, Name = name, AccountType = accountType, OpeningBalance = openingBalance },
            commandType: CommandType.StoredProcedure);
    }, logger);

    public Task UpdateAsync(int adminId, int accountId, string name, string accountType) => SqlErrors.RunAsync(async () =>
    {
        await using var cn = db.Create();
        await cn.ExecuteAsync(
            "dbo.sp_UpdateAccount",
            new { AdminId = adminId, AccountId = accountId, Name = name, AccountType = accountType },
            commandType: CommandType.StoredProcedure);
    }, logger);

    public Task ArchiveAsync(int adminId, int accountId) => SqlErrors.RunAsync(async () =>
    {
        await using var cn = db.Create();
        await cn.ExecuteAsync(
            "dbo.sp_ArchiveAccount", new { AdminId = adminId, AccountId = accountId },
            commandType: CommandType.StoredProcedure);
    }, logger);
}

public sealed class CategoryRepository(SqlConnectionFactory db, ILogger<CategoryRepository> logger) : ICategoryRepository
{
    public Task<IReadOnlyList<CategoryItem>> GetAllAsync() => SqlErrors.RunAsync(async () =>
    {
        await using var cn = db.Create();
        var rows = await cn.QueryAsync<CategoryItem>(
            """
            SELECT CategoryId, CategoryName, CategoryType, Description, UsageCount
            FROM dbo.vw_CategoryList
            ORDER BY CategoryType DESC, CategoryName
            """);
        return (IReadOnlyList<CategoryItem>)rows.AsList();
    }, logger);

    public Task<int> AddAsync(string name, string categoryType, string? description) => SqlErrors.RunAsync(async () =>
    {
        await using var cn = db.Create();
        return await cn.ExecuteScalarAsync<int>(
            "dbo.sp_AddCategory",
            new { Name = name, CategoryType = categoryType, Description = description },
            commandType: CommandType.StoredProcedure);
    }, logger);

    public Task UpdateAsync(int categoryId, string name, string? description) => SqlErrors.RunAsync(async () =>
    {
        await using var cn = db.Create();
        await cn.ExecuteAsync(
            "dbo.sp_UpdateCategory",
            new { CategoryId = categoryId, Name = name, Description = description },
            commandType: CommandType.StoredProcedure);
    }, logger);
}

public sealed class TransactionRepository(SqlConnectionFactory db, ILogger<TransactionRepository> logger) : ITransactionRepository
{
    public Task<IReadOnlyList<TransactionDetail>> GetAsync(int adminId, TransactionFilter filter, int? top = null) => SqlErrors.RunAsync(async () =>
    {
        // Filters are added as parameters only; user input is never concatenated into SQL.
        var sql = new StringBuilder();
        sql.Append(top is > 0 ? "SELECT TOP (@Top) " : "SELECT ");
        sql.Append("""
            TransactionId, AdminId, AdminName, AccountId, AccountName, AccountType, AccountIsActive,
            CategoryId, CategoryName, TransactionType, Amount, SignedAmount, TransactionDate,
            TransactionMonth, TransactionYear, Notes, CreatedAt
            FROM dbo.vw_TransactionDetails
            WHERE AdminId = @AdminId
            """);

        var p = new DynamicParameters();
        p.Add("AdminId", adminId);
        p.Add("Top", top ?? 0);

        if (filter.FromDate is { } from) { sql.Append(" AND TransactionDate >= @FromDate"); p.Add("FromDate", from.Date, DbType.Date); }
        if (filter.ToDate is { } to) { sql.Append(" AND TransactionDate <= @ToDate"); p.Add("ToDate", to.Date, DbType.Date); }
        if (filter.AccountId is { } acc) { sql.Append(" AND AccountId = @AccountId"); p.Add("AccountId", acc); }
        if (filter.CategoryId is { } cat) { sql.Append(" AND CategoryId = @CategoryId"); p.Add("CategoryId", cat); }
        if (!string.IsNullOrWhiteSpace(filter.TransactionType)) { sql.Append(" AND TransactionType = @TransactionType"); p.Add("TransactionType", filter.TransactionType); }
        if (!string.IsNullOrWhiteSpace(filter.Search))
        {
            sql.Append(" AND (Notes LIKE @Search OR CategoryName LIKE @Search OR AccountName LIKE @Search)");
            p.Add("Search", "%" + EscapeLike(filter.Search.Trim()) + "%");
        }

        sql.Append(" ORDER BY TransactionDate DESC, TransactionId DESC");

        await using var cn = db.Create();
        var rows = await cn.QueryAsync<TransactionDetail>(sql.ToString(), p);
        return (IReadOnlyList<TransactionDetail>)rows.AsList();
    }, logger);

    public Task<RecordTransactionResult> RecordAsync(int adminId, NewTransaction entry) => SqlErrors.RunAsync(async () =>
    {
        var p = new DynamicParameters();
        p.Add("AdminId", adminId);
        p.Add("AccountId", entry.AccountId);
        p.Add("CategoryId", entry.CategoryId);
        p.Add("TransactionType", entry.TransactionType);
        p.Add("Amount", entry.Amount, DbType.Decimal, precision: 18, scale: 2);
        p.Add("TransactionDate", entry.TransactionDate.Date, DbType.Date);
        p.Add("Notes", entry.Notes);

        await using var cn = db.Create();
        return await cn.QuerySingleAsync<RecordTransactionResult>(
            "dbo.sp_RecordTransaction", p, commandType: CommandType.StoredProcedure);
    }, logger);

    private static string EscapeLike(string value) =>
        value.Replace("[", "[[]").Replace("%", "[%]").Replace("_", "[_]");
}

public sealed class TransferRepository(SqlConnectionFactory db, ILogger<TransferRepository> logger) : ITransferRepository
{
    public Task<IReadOnlyList<TransferDetail>> GetAsync(int adminId, DateTime? fromDate = null, DateTime? toDate = null, int? top = null) => SqlErrors.RunAsync(async () =>
    {
        var sql = new StringBuilder();
        sql.Append(top is > 0 ? "SELECT TOP (@Top) " : "SELECT ");
        sql.Append("""
            TransferId, AdminId, AdminName, FromAccountId, FromAccountName, FromAccountType,
            ToAccountId, ToAccountName, ToAccountType, Amount, TransferDate, Notes, CreatedAt
            FROM dbo.vw_TransferHistory
            WHERE AdminId = @AdminId
            """);

        var p = new DynamicParameters();
        p.Add("AdminId", adminId);
        p.Add("Top", top ?? 0);
        if (fromDate is { } from) { sql.Append(" AND TransferDate >= @FromDate"); p.Add("FromDate", from.Date, DbType.Date); }
        if (toDate is { } to) { sql.Append(" AND TransferDate <= @ToDate"); p.Add("ToDate", to.Date, DbType.Date); }
        sql.Append(" ORDER BY TransferDate DESC, TransferId DESC");

        await using var cn = db.Create();
        var rows = await cn.QueryAsync<TransferDetail>(sql.ToString(), p);
        return (IReadOnlyList<TransferDetail>)rows.AsList();
    }, logger);

    public Task<int> TransferAsync(int adminId, NewTransfer transfer) => SqlErrors.RunAsync(async () =>
    {
        var p = new DynamicParameters();
        p.Add("AdminId", adminId);
        p.Add("FromAccountId", transfer.FromAccountId);
        p.Add("ToAccountId", transfer.ToAccountId);
        p.Add("Amount", transfer.Amount, DbType.Decimal, precision: 18, scale: 2);
        p.Add("TransferDate", transfer.TransferDate.Date, DbType.Date);
        p.Add("Notes", transfer.Notes);

        await using var cn = db.Create();
        return await cn.ExecuteScalarAsync<int>("dbo.sp_TransferFunds", p, commandType: CommandType.StoredProcedure);
    }, logger);
}

public sealed class BudgetRepository(SqlConnectionFactory db, ILogger<BudgetRepository> logger) : IBudgetRepository
{
    public Task<IReadOnlyList<MonthlyBudget>> GetForMonthAsync(int adminId, int month, int year) => SqlErrors.RunAsync(async () =>
    {
        await using var cn = db.Create();
        var rows = await cn.QueryAsync<MonthlyBudget>(
            """
            SELECT BudgetId, AdminId, CategoryId, CategoryName, BudgetMonth, BudgetYear,
                   LimitAmount, SpentAmount, RemainingAmount, PercentUsed, BudgetStatus, CreatedAt
            FROM dbo.vw_MonthlyBudgetStatus
            WHERE AdminId = @AdminId AND BudgetMonth = @Month AND BudgetYear = @Year
            ORDER BY PercentUsed DESC, CategoryName
            """,
            new { AdminId = adminId, Month = month, Year = year });
        return (IReadOnlyList<MonthlyBudget>)rows.AsList();
    }, logger);

    public Task<int> SetAsync(int adminId, int categoryId, int month, int year, decimal limitAmount) => SqlErrors.RunAsync(async () =>
    {
        var p = new DynamicParameters();
        p.Add("AdminId", adminId);
        p.Add("CategoryId", categoryId);
        p.Add("BudgetMonth", (byte)month, DbType.Byte);
        p.Add("BudgetYear", (short)year, DbType.Int16);
        p.Add("LimitAmount", limitAmount, DbType.Decimal, precision: 18, scale: 2);

        await using var cn = db.Create();
        return await cn.ExecuteScalarAsync<int>("dbo.sp_SetMonthlyBudget", p, commandType: CommandType.StoredProcedure);
    }, logger);

    public Task DeleteAsync(int adminId, int budgetId) => SqlErrors.RunAsync(async () =>
    {
        await using var cn = db.Create();
        await cn.ExecuteAsync("dbo.sp_DeleteBudget", new { AdminId = adminId, BudgetId = budgetId },
            commandType: CommandType.StoredProcedure);
    }, logger);
}

public sealed class DashboardRepository(SqlConnectionFactory db, ILogger<DashboardRepository> logger) : IDashboardRepository
{
    public Task<DashboardSummary> GetSummaryAsync(int adminId, int month, int year) => SqlErrors.RunAsync(async () =>
    {
        var p = new DynamicParameters();
        p.Add("AdminId", adminId);
        p.Add("Month", (byte)month, DbType.Byte);
        p.Add("Year", (short)year, DbType.Int16);

        await using var cn = db.Create();
        return await cn.QuerySingleAsync<DashboardSummary>("dbo.sp_GetDashboardSummary", p, commandType: CommandType.StoredProcedure);
    }, logger);
}
