using FinanceTracker.Services;
using FinanceTracker.Components;
using FinanceTracker.Data;
using FinanceTracker.Endpoints;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.Cookies;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.AspNetCore.Mvc;

var builder = WebApplication.CreateBuilder(args);

builder.Services.AddRazorComponents()
    .AddInteractiveServerComponents();

// Cookie login. Every signed-in user is an Admin with full access.
builder.Services
    .AddAuthentication(CookieAuthenticationDefaults.AuthenticationScheme)
    .AddCookie(options =>
    {
        options.LoginPath = "/login";
        options.LogoutPath = "/logout";
        options.AccessDeniedPath = "/login";
        options.Cookie.Name = "FinanceTracker.Auth";
        options.Cookie.HttpOnly = true;
        options.Cookie.SameSite = SameSiteMode.Lax;
        options.Cookie.SecurePolicy = CookieSecurePolicy.SameAsRequest;
        options.ExpireTimeSpan = TimeSpan.FromHours(8);
        options.SlidingExpiration = true;
    });
builder.Services.AddAuthorization();

// Keep the cookie-encryption keys on disk when a folder is configured (the
// Docker volume), so restarting the container does not sign everyone out.
var keysPath = builder.Configuration["DataProtection:KeysPath"];
if (!string.IsNullOrWhiteSpace(keysPath))
{
    builder.Services.AddDataProtection()
        .SetApplicationName("FinanceTracker")
        .PersistKeysToFileSystem(new DirectoryInfo(keysPath));
}
builder.Services.AddCascadingAuthenticationState();
builder.Services.AddHttpContextAccessor();

// Data access: Dapper + Microsoft.Data.SqlClient against SQL Server views and procedures.
builder.Services.AddSingleton<SqlConnectionFactory>();
builder.Services.AddScoped<IAuthRepository, AuthRepository>();
builder.Services.AddScoped<IAccountRepository, AccountRepository>();
builder.Services.AddScoped<ICategoryRepository, CategoryRepository>();
builder.Services.AddScoped<ITransactionRepository, TransactionRepository>();
builder.Services.AddScoped<ITransferRepository, TransferRepository>();
builder.Services.AddScoped<IBudgetRepository, BudgetRepository>();
builder.Services.AddScoped<IDashboardRepository, DashboardRepository>();
builder.Services.AddScoped<CurrentAdmin>();
builder.Services.AddScoped<ToastService>();

var app = builder.Build();

if (!app.Environment.IsDevelopment())
{
    app.UseExceptionHandler("/Error", createScopeForErrors: true);
}
app.UseStatusCodePagesWithReExecute("/not-found", createScopeForStatusCodePages: true);

// Inside Docker the app serves plain HTTP on port 8080, so HTTPS redirection
// is only turned on when explicitly requested.
if (app.Configuration.GetValue<bool>("UseHttpsRedirection"))
{
    app.UseHsts();
    app.UseHttpsRedirection();
}

app.UseAuthentication();
app.UseAuthorization();
app.UseAntiforgery();

app.MapStaticAssets();
app.MapRazorComponents<App>()
    .AddInteractiveServerRenderMode();

// Sign out (POST with antiforgery token from the sidebar form).
app.MapPost("/logout", async (HttpContext http, [FromForm] string? returnUrl) =>
{
    await http.SignOutAsync(CookieAuthenticationDefaults.AuthenticationScheme);
    return Results.LocalRedirect("/login");
});

// CSV export of transaction history. Reads vw_TransactionDetails through the repository.
app.MapGet("/export/transactions.csv", ExportEndpoints.ExportTransactionsAsync)
   .RequireAuthorization();

app.Run();
