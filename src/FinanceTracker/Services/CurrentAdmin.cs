using System.Security.Claims;
using Microsoft.AspNetCore.Components.Authorization;

namespace FinanceTracker.Services;

/// <summary>
/// Gives components the signed-in Admin's Id and name.
/// Usage in a page:  var adminId = await CurrentAdmin.GetIdAsync();
/// </summary>
public sealed class CurrentAdmin(AuthenticationStateProvider authState)
{
    public async Task<int> GetIdAsync()
    {
        var user = (await authState.GetAuthenticationStateAsync()).User;
        var id = user.FindFirstValue(ClaimTypes.NameIdentifier);
        return int.TryParse(id, out var adminId)
            ? adminId
            : throw new InvalidOperationException("No signed-in Admin.");
    }

    public async Task<string> GetNameAsync()
    {
        var user = (await authState.GetAuthenticationStateAsync()).User;
        return user.FindFirstValue(ClaimTypes.Name) ?? "Admin";
    }
}
