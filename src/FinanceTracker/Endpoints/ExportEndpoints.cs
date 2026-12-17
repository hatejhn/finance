using System.Globalization;
using System.Security.Claims;
using System.Text;
using FinanceTracker.Data;
using FinanceTracker.Models;

namespace FinanceTracker.Endpoints;

/// <summary>
/// CSV download of the transaction history. Mapped in Program.cs as
/// GET /export/transactions.csv (requires a signed-in Admin).
/// Query string: from, to (yyyy-MM-dd), account, category, type (INCOME/EXPENSE), q.
/// </summary>
public static class ExportEndpoints
{
    private const int MaxSearchLength = 100;
    private static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

    public static async Task<IResult> ExportTransactionsAsync(
        HttpContext http,
        ITransactionRepository repo,
        DateTime? from,
        DateTime? to,
        int? account,
        int? category,
        string? type,
        string? q)
    {
        if (!int.TryParse(http.User.FindFirstValue(ClaimTypes.NameIdentifier), out var adminId))
            return Results.Unauthorized();

        string? entryType = null;
        if (!string.IsNullOrWhiteSpace(type))
        {
            entryType = type.Trim().ToUpperInvariant();
            if (entryType is not (EntryTypes.Income or EntryTypes.Expense))
                return Results.Problem("Type must be INCOME or EXPENSE.", statusCode: StatusCodes.Status400BadRequest);
        }

        var search = string.IsNullOrWhiteSpace(q) ? null : q.Trim();
        if (search is { Length: > MaxSearchLength })
            search = search[..MaxSearchLength];

        var filter = new TransactionFilter
        {
            FromDate = from?.Date,
            ToDate = to?.Date,
            AccountId = account,
            CategoryId = category,
            TransactionType = entryType,
            Search = search
        };

        IReadOnlyList<TransactionDetail> rows;
        try
        {
            rows = await repo.GetAsync(adminId, filter);
        }
        catch (BusinessRuleException ex)
        {
            return Results.Problem(ex.Message, statusCode: StatusCodes.Status503ServiceUnavailable);
        }

        var csv = new StringBuilder();
        csv.Append("Date,Type,Category,Account,Amount,SignedAmount,Notes,TransactionId\r\n");
        foreach (var r in rows)
        {
            csv.Append(r.TransactionDate.ToString("yyyy-MM-dd", Inv)).Append(',')
               .Append(Text(r.TransactionType)).Append(',')
               .Append(Text(r.CategoryName)).Append(',')
               .Append(Text(r.AccountName)).Append(',')
               .Append(r.Amount.ToString("0.00", Inv)).Append(',')
               .Append(r.SignedAmount.ToString("0.00", Inv)).Append(',')
               .Append(Text(r.Notes)).Append(',')
               .Append(r.TransactionId.ToString(Inv))
               .Append("\r\n");
        }

        // UTF-8 with BOM so Excel reads the peso sign and accented names correctly.
        var encoding = new UTF8Encoding(encoderShouldEmitUTF8Identifier: true);
        var bytes = encoding.GetPreamble().Concat(encoding.GetBytes(csv.ToString())).ToArray();

        http.Response.Headers.CacheControl = "no-store";
        return Results.File(bytes, "text/csv; charset=utf-8", $"transactions-{DateTime.Today:yyyyMMdd}.csv");
    }

    /// <summary>
    /// A text cell: neutralizes spreadsheet formulas (CSV injection) by prefixing a
    /// single quote, then applies RFC 4180 quoting.
    /// </summary>
    internal static string Text(string? value)
    {
        if (string.IsNullOrEmpty(value)) return "";

        if (value[0] is '=' or '+' or '-' or '@' or '\t' or '\r')
            value = "'" + value;

        return value.IndexOfAny(['"', ',', '\r', '\n']) >= 0
            ? "\"" + value.Replace("\"", "\"\"") + "\""
            : value;
    }
}
