using Microsoft.Data.SqlClient;

namespace FinanceTracker.Data;

/// <summary>
/// A rule enforced by SQL Server was broken (for example "Not enough money").
/// The message is safe to show to the user.
/// </summary>
public sealed class BusinessRuleException(string message, int errorNumber = 0, Exception? inner = null)
    : Exception(message, inner)
{
    public int ErrorNumber { get; } = errorNumber;
}

internal static class SqlErrors
{
    /// <summary>
    /// Runs a database call and turns SQL Server errors into BusinessRuleException.
    /// THROW 50001-50099 from our procedures and the built-in constraint errors
    /// (CHECK 547, UNIQUE 2627/2601) become friendly messages. Anything else is
    /// logged and replaced with a generic message so internals never leak.
    /// </summary>
    public static async Task<T> RunAsync<T>(Func<Task<T>> action, ILogger logger)
    {
        try
        {
            return await action();
        }
        catch (SqlException ex) when (ex.Number is >= 50000 and < 51000)
        {
            throw new BusinessRuleException(ex.Message, ex.Number, ex);
        }
        catch (SqlException ex) when (ex.Number is 2627 or 2601)
        {
            throw new BusinessRuleException("That record already exists.", ex.Number, ex);
        }
        catch (SqlException ex) when (ex.Number == 547)
        {
            logger.LogWarning(ex, "Constraint violation");
            throw new BusinessRuleException("The database rejected this change because it breaks a data rule.", ex.Number, ex);
        }
        catch (SqlException ex)
        {
            logger.LogError(ex, "Database error {Number}", ex.Number);
            throw new BusinessRuleException("Could not reach the database. Check that SQL Server is running and try again.", ex.Number, ex);
        }
    }

    public static Task RunAsync(Func<Task> action, ILogger logger) =>
        RunAsync(async () => { await action(); return 0; }, logger);
}
