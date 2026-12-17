# Finance Tracker web app (Blazor, .NET 10)
# Build stage: restore, then publish a Release build.
FROM mcr.microsoft.com/dotnet/sdk:10.0 AS build
WORKDIR /src

# Copy only the project file first so the restore layer is cached
# until the package references change.
COPY src/FinanceTracker/FinanceTracker.csproj src/FinanceTracker/
RUN dotnet restore src/FinanceTracker/FinanceTracker.csproj

COPY src/ src/
RUN dotnet publish src/FinanceTracker/FinanceTracker.csproj \
    -c Release \
    -o /app/publish \
    --no-restore \
    /p:UseAppHost=false

# Runtime stage: ASP.NET Core runtime only.
FROM mcr.microsoft.com/dotnet/aspnet:10.0 AS runtime
WORKDIR /app

# Folder for the Data Protection keys (cookie encryption). It is created
# here and owned by the non-root app user, so the named volume mounted on
# /keys inherits that ownership and stays writable.
RUN mkdir -p /keys && chown "$APP_UID:$APP_UID" /keys

COPY --from=build /app/publish .

ENV ASPNETCORE_HTTP_PORTS=8080 \
    DataProtection__KeysPath=/keys
EXPOSE 8080

USER $APP_UID
ENTRYPOINT ["dotnet", "FinanceTracker.dll"]
