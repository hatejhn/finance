/* =====================================================================
   Finance Tracker - Least-privilege login for the web app
   ---------------------------------------------------------------------
   Creates a SQL Server login and database user for the Blazor app that
   can ONLY:
       - EXECUTE the 12 stored procedures, and
       - SELECT from the 5 views.
   It can NOT read or change any of the 6 tables directly.

   How to run (the password is passed as a sqlcmd variable)
       docker compose cp database/security.sql db:/tmp/security.sql
       docker compose exec db bash -c '/opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -b -v AppPassword="Your#AppPass2026" -i /tmp/security.sql'
   Inside a container that mounts ./database at /database:
       /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -b -v AppPassword="Your#AppPass2026" -i /database/security.sql
   If -v AppPassword is missing, sqlcmd stops with
   "'AppPassword' scripting variable not defined" and changes nothing.

   Password rules: at least 8 characters with 3 of: upper case, lower
   case, digit, symbol. Do not use a single quote ('), $ or ; because
   they break the SQL string, Docker Compose or the connection string.

   Safe to run more than once: the login and user are created only when
   missing; on later runs the password is updated and the permissions
   are applied again (GRANT and DENY can be repeated).

   Switching the app to this login (files not changed by this script)
   ------------------------------------------------------------------
   1. Add the password to .env, for example:
          APP_DB_PASSWORD=Your#AppPass2026
   2. In docker-compose.yml, service "web", change the connection string
      to use the new login instead of sa:
          ConnectionStrings__FinanceTrackerDb: "Server=db,1433;Database=FinanceTrackerDb;User Id=financetracker_app;Password=${APP_DB_PASSWORD};TrustServerCertificate=True;Encrypt=True"
      For "dotnet run" on the Mac, the same idea in appsettings or as an
      environment variable:
          ConnectionStrings__FinanceTrackerDb="Server=localhost,1433;Database=FinanceTrackerDb;User Id=financetracker_app;Password=...;TrustServerCertificate=True;Encrypt=True"
   3. Run this script with the same password, then restart the app:
          docker compose up -d web
   The db-init container keeps using sa, because creating tables,
   views and procedures needs more rights than the app should have.

   Ownership chaining (why DENY on tables does not break the app)
   --------------------------------------------------------------
   All tables, views and procedures are owned by the same owner (dbo).
   When the app runs dbo.sp_RecordTransaction, SQL Server checks the
   EXECUTE permission on the procedure only. When that procedure then
   reads or updates dbo.Accounts, which has the SAME owner, SQL Server
   skips the permission check on the table. This is an unbroken
   ownership chain. The same applies when the app SELECTs from a view
   that reads tables owned by dbo. So:
       - EXEC dbo.sp_RecordTransaction ...      works
       - SELECT * FROM dbo.vw_AccountSummary    works
       - SELECT * FROM dbo.Accounts             fails (error 229)
       - UPDATE dbo.Accounts SET Balance = ...  fails (error 229)
   The app can only change data through the procedures, so every
   business rule (no negative balance, matching category, ...) always
   runs. The chain breaks for dynamic SQL (EXEC of a string) inside a
   procedure; none of the Finance Tracker procedures use it.
   ===================================================================== */

/* ---------------------------------------------------------------------
   Step 1: server login (lives in master)
   --------------------------------------------------------------------- */
USE master;
GO

IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'financetracker_app')
BEGIN
    CREATE LOGIN financetracker_app
        WITH PASSWORD = N'$(AppPassword)',
             DEFAULT_DATABASE = FinanceTrackerDb,
             CHECK_POLICY = ON,        -- apply the password complexity rules
             CHECK_EXPIRATION = OFF;   -- an app password should not expire on its own
    PRINT 'Created login financetracker_app.';
END
ELSE
BEGIN
    -- Login already exists: set the password given on this run and
    -- make sure it is enabled and points at the right database.
    ALTER LOGIN financetracker_app WITH PASSWORD = N'$(AppPassword)';
    ALTER LOGIN financetracker_app WITH DEFAULT_DATABASE = FinanceTrackerDb;
    ALTER LOGIN financetracker_app ENABLE;
    PRINT 'Login financetracker_app already existed. Password updated.';
END
GO

/* ---------------------------------------------------------------------
   Step 2: database user mapped to the login
   --------------------------------------------------------------------- */
USE FinanceTrackerDb;
GO

IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = N'financetracker_app')
BEGIN
    CREATE USER financetracker_app FOR LOGIN financetracker_app WITH DEFAULT_SCHEMA = dbo;
    PRINT 'Created database user financetracker_app.';
END
ELSE
BEGIN
    -- Re-links the user to the login. This repairs an "orphaned" user,
    -- for example after the database was restored from a backup.
    ALTER USER financetracker_app WITH LOGIN = financetracker_app, DEFAULT_SCHEMA = dbo;
    PRINT 'Database user financetracker_app already existed. Re-linked to the login.';
END
GO

/* ---------------------------------------------------------------------
   Step 3: role app_executor holds every permission. The user only gets
   rights by being a member of this role, which keeps them in one place.
   --------------------------------------------------------------------- */
IF DATABASE_PRINCIPAL_ID(N'app_executor') IS NULL
BEGIN
    CREATE ROLE app_executor AUTHORIZATION dbo;
    PRINT 'Created role app_executor.';
END
GO

IF NOT EXISTS (SELECT 1
               FROM sys.database_role_members AS rm
               JOIN sys.database_principals  AS r ON r.principal_id = rm.role_principal_id
               JOIN sys.database_principals  AS m ON m.principal_id = rm.member_principal_id
               WHERE r.name = N'app_executor' AND m.name = N'financetracker_app')
BEGIN
    ALTER ROLE app_executor ADD MEMBER financetracker_app;
    PRINT 'Added financetracker_app to app_executor.';
END
GO

-- Least privilege: take the user out of any broad fixed role it may
-- have been given by hand (for example while debugging).
DECLARE @FixedRole SYSNAME;
DECLARE @Sql NVARCHAR(400);

DECLARE role_cursor CURSOR LOCAL FAST_FORWARD FOR
    SELECT r.name
    FROM sys.database_role_members AS rm
    JOIN sys.database_principals  AS r ON r.principal_id = rm.role_principal_id
    JOIN sys.database_principals  AS m ON m.principal_id = rm.member_principal_id
    WHERE m.name = N'financetracker_app'
      AND r.name IN (N'db_owner', N'db_datareader', N'db_datawriter', N'db_ddladmin',
                     N'db_securityadmin', N'db_accessadmin', N'db_backupoperator');

OPEN role_cursor;
FETCH NEXT FROM role_cursor INTO @FixedRole;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @Sql = N'ALTER ROLE ' + QUOTENAME(@FixedRole) + N' DROP MEMBER financetracker_app;';
    EXEC sys.sp_executesql @Sql;
    PRINT CONCAT(N'Removed financetracker_app from ', @FixedRole, N'.');
    FETCH NEXT FROM role_cursor INTO @FixedRole;
END
CLOSE role_cursor;
DEALLOCATE role_cursor;
GO

/* ---------------------------------------------------------------------
   Step 4: EXECUTE on each stored procedure, by name
   (no blanket GRANT EXECUTE on the schema, so a new procedure is not
   callable by the app until someone grants it on purpose)
   --------------------------------------------------------------------- */
GRANT EXECUTE ON OBJECT::dbo.sp_RegisterAdmin       TO app_executor;
GRANT EXECUTE ON OBJECT::dbo.sp_GetAdminForLogin    TO app_executor;
GRANT EXECUTE ON OBJECT::dbo.sp_AddAccount          TO app_executor;
GRANT EXECUTE ON OBJECT::dbo.sp_UpdateAccount       TO app_executor;
GRANT EXECUTE ON OBJECT::dbo.sp_ArchiveAccount      TO app_executor;
GRANT EXECUTE ON OBJECT::dbo.sp_AddCategory         TO app_executor;
GRANT EXECUTE ON OBJECT::dbo.sp_UpdateCategory      TO app_executor;
GRANT EXECUTE ON OBJECT::dbo.sp_RecordTransaction   TO app_executor;
GRANT EXECUTE ON OBJECT::dbo.sp_TransferFunds       TO app_executor;
GRANT EXECUTE ON OBJECT::dbo.sp_SetMonthlyBudget    TO app_executor;
GRANT EXECUTE ON OBJECT::dbo.sp_DeleteBudget        TO app_executor;
GRANT EXECUTE ON OBJECT::dbo.sp_GetDashboardSummary TO app_executor;
GO

/* ---------------------------------------------------------------------
   Step 5: SELECT on each view, by name (the app reads only views)
   --------------------------------------------------------------------- */
GRANT SELECT ON OBJECT::dbo.vw_AccountSummary      TO app_executor;
GRANT SELECT ON OBJECT::dbo.vw_TransactionDetails  TO app_executor;
GRANT SELECT ON OBJECT::dbo.vw_TransferHistory     TO app_executor;
GRANT SELECT ON OBJECT::dbo.vw_MonthlyBudgetStatus TO app_executor;
GRANT SELECT ON OBJECT::dbo.vw_CategoryList        TO app_executor;
GO

/* ---------------------------------------------------------------------
   Step 6: DENY direct table access
   DENY wins over any GRANT the user might get from another role.
   Ownership chaining (see the header) still lets the procedures and
   views use these tables on the app's behalf.
   --------------------------------------------------------------------- */
DENY SELECT, INSERT, UPDATE, DELETE ON OBJECT::dbo.Admins       TO app_executor;
DENY SELECT, INSERT, UPDATE, DELETE ON OBJECT::dbo.Accounts     TO app_executor;
DENY SELECT, INSERT, UPDATE, DELETE ON OBJECT::dbo.Categories   TO app_executor;
DENY SELECT, INSERT, UPDATE, DELETE ON OBJECT::dbo.Transactions TO app_executor;
DENY SELECT, INSERT, UPDATE, DELETE ON OBJECT::dbo.Transfers    TO app_executor;
DENY SELECT, INSERT, UPDATE, DELETE ON OBJECT::dbo.Budgets      TO app_executor;
GO

PRINT 'Permissions applied to role app_executor.';
GO

/* =====================================================================
   Verification
   ---------------------------------------------------------------------
   EXECUTE AS USER runs the next statements with the app user's rights,
   REVERT switches back to sa. Expected output:
     - fn_my_permissions lists EXECUTE for each procedure, SELECT for
       each view, and "(none)" for each table;
     - reading dbo.Accounts directly fails with error 229;
     - reading a view and calling a procedure both work.
   If table access is NOT denied, the script ends with an error so
   sqlcmd -b returns a non-zero exit code.
   ===================================================================== */
SET NOCOUNT ON;

DECLARE @Objects TABLE (ObjectName NVARCHAR(128), Kind NVARCHAR(20), SortOrder INT);
INSERT INTO @Objects (ObjectName, Kind, SortOrder) VALUES
    (N'dbo.Admins',                 N'Table',     1),
    (N'dbo.Accounts',               N'Table',     1),
    (N'dbo.Categories',             N'Table',     1),
    (N'dbo.Transactions',           N'Table',     1),
    (N'dbo.Transfers',              N'Table',     1),
    (N'dbo.Budgets',                N'Table',     1),
    (N'dbo.vw_AccountSummary',      N'View',      2),
    (N'dbo.vw_TransactionDetails',  N'View',      2),
    (N'dbo.vw_TransferHistory',     N'View',      2),
    (N'dbo.vw_MonthlyBudgetStatus', N'View',      2),
    (N'dbo.vw_CategoryList',        N'View',      2),
    (N'dbo.sp_RegisterAdmin',       N'Procedure', 3),
    (N'dbo.sp_GetAdminForLogin',    N'Procedure', 3),
    (N'dbo.sp_AddAccount',          N'Procedure', 3),
    (N'dbo.sp_UpdateAccount',       N'Procedure', 3),
    (N'dbo.sp_ArchiveAccount',      N'Procedure', 3),
    (N'dbo.sp_AddCategory',         N'Procedure', 3),
    (N'dbo.sp_UpdateCategory',      N'Procedure', 3),
    (N'dbo.sp_RecordTransaction',   N'Procedure', 3),
    (N'dbo.sp_TransferFunds',       N'Procedure', 3),
    (N'dbo.sp_SetMonthlyBudget',    N'Procedure', 3),
    (N'dbo.sp_DeleteBudget',        N'Procedure', 3),
    (N'dbo.sp_GetDashboardSummary', N'Procedure', 3);

DECLARE @Perms TABLE (ObjectName NVARCHAR(128), Kind NVARCHAR(20), SortOrder INT, PermissionName NVARCHAR(128));
DECLARE @TableErr INT, @UpdateErr INT, @ViewErr INT, @ProcErr INT;
DECLARE @Dummy INT;
DECLARE @Login TABLE (AdminId INT, FullName NVARCHAR(100), Email NVARCHAR(150), PasswordHash NVARCHAR(256));

PRINT '';
PRINT 'Verification: running as user financetracker_app';

EXECUTE AS USER = N'financetracker_app';

    -- Effective permissions on each object, as the app user sees them.
    -- subentity_name is filled for column-level rows; we keep object-level rows only.
    INSERT INTO @Perms (ObjectName, Kind, SortOrder, PermissionName)
    SELECT o.ObjectName, o.Kind, o.SortOrder, ISNULL(p.permission_name, N'(none)')
    FROM @Objects AS o
    OUTER APPLY sys.fn_my_permissions(o.ObjectName, N'OBJECT') AS p
    WHERE p.subentity_name IS NULL OR p.subentity_name = N'';

    -- Direct table read: must fail with 229 (permission denied)
    BEGIN TRY
        SELECT @Dummy = COUNT(*) FROM dbo.Accounts;
    END TRY
    BEGIN CATCH
        SET @TableErr = ERROR_NUMBER();
    END CATCH;

    -- Direct table write: must fail with 229. WHERE 1 = 0 means it
    -- would change no row even if it were allowed.
    BEGIN TRY
        UPDATE dbo.Accounts SET Balance = Balance WHERE 1 = 0;
    END TRY
    BEGIN CATCH
        SET @UpdateErr = ERROR_NUMBER();
    END CATCH;

    -- Read through a view: must work (ownership chain dbo -> dbo)
    BEGIN TRY
        SELECT @Dummy = COUNT(*) FROM dbo.vw_AccountSummary;
    END TRY
    BEGIN CATCH
        SET @ViewErr = ERROR_NUMBER();
    END CATCH;

    -- Call a read-only procedure: must work. An unknown email returns no
    -- row; INSERT ... EXEC keeps the empty result set out of the output.
    BEGIN TRY
        INSERT INTO @Login EXEC dbo.sp_GetAdminForLogin @Email = N'nobody@financetracker.invalid';
    END TRY
    BEGIN CATCH
        SET @ProcErr = ERROR_NUMBER();
    END CATCH;

REVERT;   -- back to sa

-- Show the effective permissions (one row per object and permission)
SELECT Kind, ObjectName, PermissionName AS EffectivePermission
FROM @Perms
ORDER BY SortOrder, ObjectName, PermissionName;

-- Turn the checks into PASS / FAIL lines
DECLARE @Failed INT = 0;
DECLARE @TablesWithAccess INT =
    (SELECT COUNT(*) FROM @Perms WHERE Kind = N'Table' AND PermissionName IN (N'SELECT', N'INSERT', N'UPDATE', N'DELETE'));
DECLARE @ViewsWithSelect INT =
    (SELECT COUNT(*) FROM @Perms WHERE Kind = N'View' AND PermissionName = N'SELECT');
DECLARE @ProcsWithExecute INT =
    (SELECT COUNT(*) FROM @Perms WHERE Kind = N'Procedure' AND PermissionName = N'EXECUTE');

IF @TablesWithAccess = 0
    PRINT 'PASS  No SELECT, INSERT, UPDATE or DELETE on any of the 6 tables';
ELSE
BEGIN
    PRINT CONCAT('FAIL  ', @TablesWithAccess, ' table permission(s) still granted');
    SET @Failed += 1;
END

IF @ViewsWithSelect = 5
    PRINT 'PASS  SELECT on all 5 views';
ELSE
BEGIN
    PRINT CONCAT('FAIL  SELECT on ', @ViewsWithSelect, ' of 5 views');
    SET @Failed += 1;
END

IF @ProcsWithExecute = 12
    PRINT 'PASS  EXECUTE on all 12 stored procedures';
ELSE
BEGIN
    PRINT CONCAT('FAIL  EXECUTE on ', @ProcsWithExecute, ' of 12 stored procedures');
    SET @Failed += 1;
END

IF @TableErr = 229
    PRINT 'PASS  SELECT FROM dbo.Accounts is denied (error 229)';
ELSE
BEGIN
    PRINT CONCAT('FAIL  SELECT FROM dbo.Accounts returned error ', ISNULL(CAST(@TableErr AS VARCHAR(12)), 'none'));
    SET @Failed += 1;
END

IF @UpdateErr = 229
    PRINT 'PASS  UPDATE dbo.Accounts is denied (error 229)';
ELSE
BEGIN
    PRINT CONCAT('FAIL  UPDATE dbo.Accounts returned error ', ISNULL(CAST(@UpdateErr AS VARCHAR(12)), 'none'));
    SET @Failed += 1;
END

IF @ViewErr IS NULL
    PRINT 'PASS  SELECT FROM dbo.vw_AccountSummary works (ownership chaining)';
ELSE
BEGIN
    PRINT CONCAT('FAIL  SELECT FROM dbo.vw_AccountSummary returned error ', @ViewErr);
    SET @Failed += 1;
END

IF @ProcErr IS NULL
    PRINT 'PASS  EXEC dbo.sp_GetAdminForLogin works (ownership chaining)';
ELSE
BEGIN
    PRINT CONCAT('FAIL  EXEC dbo.sp_GetAdminForLogin returned error ', @ProcErr);
    SET @Failed += 1;
END

IF @Failed > 0
    RAISERROR(N'%d security check(s) failed.', 16, 1, @Failed);
ELSE
    PRINT 'Security setup verified.';
GO

-- Safety net: if a statement above stopped the batch before REVERT ran,
-- switch back to the original login here.
IF USER_NAME() = N'financetracker_app'
    REVERT;
GO
