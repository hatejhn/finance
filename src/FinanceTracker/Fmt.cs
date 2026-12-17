using System.Globalization;

namespace FinanceTracker;

/// <summary>Shared display formatting so every page shows money and dates the same way.</summary>
public static class Fmt
{
    // Philippine peso to match the sample data. Change here to switch currency app-wide.
    public const string CurrencySymbol = "₱";
    private static readonly CultureInfo Culture = CultureInfo.GetCultureInfo("en-US");

    /// <summary>₱12,345.00</summary>
    public static string Money(decimal value) =>
        (value < 0 ? "−" : "") + CurrencySymbol + Math.Abs(value).ToString("N2", Culture);

    /// <summary>+₱1,000.00 / −₱250.00 (for income/expense rows).</summary>
    public static string SignedMoney(decimal value) =>
        (value >= 0 ? "+" : "−") + CurrencySymbol + Math.Abs(value).ToString("N2", Culture);

    /// <summary>Dec 17, 2026</summary>
    public static string Date(DateTime value) => value.ToString("MMM d, yyyy", Culture);

    /// <summary>December 2026</summary>
    public static string MonthYear(int month, int year) =>
        new DateTime(year, month, 1).ToString("MMMM yyyy", Culture);

    /// <summary>42%</summary>
    public static string Percent(decimal value) => value.ToString("0.#", Culture) + "%";
}
