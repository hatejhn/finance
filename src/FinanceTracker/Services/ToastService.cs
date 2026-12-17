namespace FinanceTracker.Services;

/// <summary>
/// Short confirmation messages shown bottom-right ("Expense saved").
/// Scoped per circuit. Usage: Toasts.Success("Account added");
/// </summary>
public sealed class ToastService
{
    public sealed record Toast(Guid Id, string Message, bool IsError);

    private readonly List<Toast> _items = [];
    public IReadOnlyList<Toast> Items => _items;
    public event Action? Changed;

    public void Success(string message) => Add(message, false);
    public void Error(string message) => Add(message, true);

    public void Dismiss(Guid id)
    {
        _items.RemoveAll(t => t.Id == id);
        Changed?.Invoke();
    }

    private void Add(string message, bool isError)
    {
        var toast = new Toast(Guid.NewGuid(), message, isError);
        _items.Add(toast);
        Changed?.Invoke();
        _ = Task.Delay(isError ? 6000 : 3500).ContinueWith(_ => Dismiss(toast.Id));
    }
}
