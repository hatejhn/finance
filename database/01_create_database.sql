/* =====================================================================
   Finance Tracker - Script 01: Create database
   ---------------------------------------------------------------------
   Creates the FinanceTrackerDb database if it does not exist yet.
   Every script in this folder is safe to run more than once.
   ===================================================================== */
IF DB_ID(N'FinanceTrackerDb') IS NULL
BEGIN
    CREATE DATABASE FinanceTrackerDb;
END
GO
