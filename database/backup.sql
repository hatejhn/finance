/* =====================================================================
   Finance Tracker - Backup FinanceTrackerDb
   ---------------------------------------------------------------------
   Steps
     1. DBCC CHECKDB: make sure the database is not damaged before we
        back it up (a backup of a broken database is not useful).
     2. Switch to the FULL recovery model if needed, so log backups
        (point-in-time restore) are possible.
     3. Create the backup folder if it is missing.
     4. Full backup  -> FinanceTrackerDb_full_yyyymmdd_hhmmss.bak
     5. Log backup   -> FinanceTrackerDb_log_yyyymmdd_hhmmss.trn
     6. RESTORE VERIFYONLY on both files (readable and checksums OK).
   Every backup uses CHECKSUM (SQL Server checks each page while
   writing) and INIT (a new file holds only this backup). COMPRESSION is
   used when the edition supports it; the Developer edition in
   docker-compose.yml does.

   How to run
       make backup
   The Makefile copies this file into the db container, runs it, then
   copies the backup folder to ./backups on your Mac. By hand:
       docker compose cp database/backup.sql db:/tmp/backup.sql
       docker compose exec db bash -c '/opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -b -v BackupDir="/var/opt/mssql/backup" -i /tmp/backup.sql'
       docker compose cp db:/var/opt/mssql/backup ./backups
   Inside a container that mounts ./database at /database:
       /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -b -v BackupDir="/var/opt/mssql/backup" -i /database/backup.sql

   -v BackupDir is required (the Makefile passes it). It is a folder
   INSIDE the db container. /var/opt/mssql is the mssql-data volume, so
   the files survive "docker compose down" but NOT "make reset"
   (which deletes the volume). Copy them to the Mac to keep them.

   Because of -b, sqlcmd stops at the first batch that fails. If
   DBCC CHECKDB finds damage, no backup is taken.
   ===================================================================== */
USE master;
GO

SET NOCOUNT ON;

/* ---------------------------------------------------------------------
   Step 1: consistency check
   NO_INFOMSGS hides the long list of "0 errors" lines; any real problem
   is still reported as an error and stops the script.
   --------------------------------------------------------------------- */
PRINT 'Step 1: DBCC CHECKDB on FinanceTrackerDb...';
DBCC CHECKDB (N'FinanceTrackerDb') WITH NO_INFOMSGS, ALL_ERRORMSGS;
PRINT 'DBCC CHECKDB found no problems.';
GO

/* ---------------------------------------------------------------------
   Step 2: recovery model
   SIMPLE recovery reuses the log and does not allow log backups.
   FULL keeps the log until it is backed up. The full backup in step 4
   starts the log chain, so the log backup in step 5 is valid.
   Note: in FULL recovery the log file keeps growing until the next log
   backup, so run "make backup" regularly (or switch back to SIMPLE with
   ALTER DATABASE FinanceTrackerDb SET RECOVERY SIMPLE if you only need
   full backups).
   --------------------------------------------------------------------- */
DECLARE @Recovery NVARCHAR(60) =
    (SELECT recovery_model_desc FROM sys.databases WHERE name = N'FinanceTrackerDb');

IF @Recovery IS NULL
BEGIN
    RAISERROR(N'Database FinanceTrackerDb does not exist.', 16, 1);
    RETURN;
END

IF @Recovery <> N'FULL'
BEGIN
    ALTER DATABASE FinanceTrackerDb SET RECOVERY FULL;
    PRINT CONCAT(N'Step 2: recovery model changed from ', @Recovery, N' to FULL.');
END
ELSE
    PRINT 'Step 2: recovery model is already FULL.';
GO

/* ---------------------------------------------------------------------
   Step 3: backup folder
   xp_create_subdir creates the folder (and any parent folders) and does
   nothing if it already exists. It works with Linux paths.
   --------------------------------------------------------------------- */
DECLARE @Dir NVARCHAR(260) = N'$(BackupDir)';
EXEC master.dbo.xp_create_subdir @Dir;
PRINT CONCAT(N'Step 3: backup folder ready: ', @Dir);
GO

/* ---------------------------------------------------------------------
   Steps 4-6 run in one batch so they share the file names.
   --------------------------------------------------------------------- */
DECLARE @Dir      NVARCHAR(260) = N'$(BackupDir)';
DECLARE @Stamp    NVARCHAR(20)  = FORMAT(SYSDATETIME(), N'yyyyMMdd_HHmmss');
DECLARE @FullFile NVARCHAR(400);
DECLARE @LogFile  NVARCHAR(400);
DECLARE @FullName NVARCHAR(128) = N'FinanceTrackerDb full backup ' + @Stamp;
DECLARE @LogName  NVARCHAR(128) = N'FinanceTrackerDb log backup '  + @Stamp;

-- Add a trailing slash if the folder was given without one
IF RIGHT(@Dir, 1) <> N'/' SET @Dir = @Dir + N'/';
SET @FullFile = @Dir + N'FinanceTrackerDb_full_' + @Stamp + N'.bak';
SET @LogFile  = @Dir + N'FinanceTrackerDb_log_'  + @Stamp + N'.trn';

-- Backup compression is not available in the Express and Web editions.
-- Developer (used in docker-compose.yml), Standard and Enterprise have it.
DECLARE @Edition NVARCHAR(128) = CAST(SERVERPROPERTY('Edition') AS NVARCHAR(128));
DECLARE @CanCompress BIT =
    CASE WHEN @Edition LIKE N'Express%' OR @Edition LIKE N'Web%' THEN 0 ELSE 1 END;

PRINT CONCAT(N'Edition: ', @Edition, N'. Compression: ', CASE WHEN @CanCompress = 1 THEN N'on' ELSE N'off' END, N'.');

/* ---------- Step 4: full backup ---------- */
PRINT CONCAT(N'Step 4: full backup to ', @FullFile);
IF @CanCompress = 1
    BACKUP DATABASE FinanceTrackerDb
        TO DISK = @FullFile
        WITH COMPRESSION, CHECKSUM, INIT, NAME = @FullName, STATS = 25;
ELSE
    BACKUP DATABASE FinanceTrackerDb
        TO DISK = @FullFile
        WITH CHECKSUM, INIT, NAME = @FullName, STATS = 25;

/* ---------- Step 5: transaction log backup ---------- */
PRINT CONCAT(N'Step 5: log backup to ', @LogFile);
IF @CanCompress = 1
    BACKUP LOG FinanceTrackerDb
        TO DISK = @LogFile
        WITH COMPRESSION, CHECKSUM, INIT, NAME = @LogName, STATS = 25;
ELSE
    BACKUP LOG FinanceTrackerDb
        TO DISK = @LogFile
        WITH CHECKSUM, INIT, NAME = @LogName, STATS = 25;

/* ---------- Step 6: verify both files ----------
   VERIFYONLY reads the whole backup and checks the page checksums
   without restoring anything. */
PRINT 'Step 6: verifying the full backup...';
RESTORE VERIFYONLY FROM DISK = @FullFile WITH CHECKSUM;
PRINT 'Step 6: verifying the log backup...';
RESTORE VERIFYONLY FROM DISK = @LogFile WITH CHECKSUM;

-- The two backups just taken, from the backup history in msdb
SELECT TOP (2)
       bs.backup_finish_date                                  AS FinishedAt,
       CASE bs.type WHEN 'D' THEN 'Full' WHEN 'L' THEN 'Log' ELSE bs.type END AS BackupType,
       bmf.physical_device_name                               AS FilePath,
       CAST(bs.backup_size / 1048576.0 AS DECIMAL(10,2))            AS SizeMB,
       CAST(bs.compressed_backup_size / 1048576.0 AS DECIMAL(10,2)) AS CompressedMB,
       bs.has_backup_checksums                                AS HasChecksums
FROM msdb.dbo.backupset AS bs
JOIN msdb.dbo.backupmediafamily AS bmf ON bmf.media_set_id = bs.media_set_id
WHERE bs.database_name = N'FinanceTrackerDb'
ORDER BY bs.backup_finish_date DESC, bs.backup_set_id DESC;

PRINT '';
PRINT CONCAT(N'Backup finished. Files: ', @FullFile, N' and ', @LogFile);
PRINT N'Copy them to your Mac with: docker compose cp db:/var/opt/mssql/backup ./backups';
GO

/* =====================================================================
   Restoring (example only - everything below is commented out)
   ---------------------------------------------------------------------
   WARNING: WITH REPLACE overwrites the current FinanceTrackerDb. Any
   change made after the backup is lost. Take a fresh backup first if
   you might need the current data.

   1. Copy a backup from the Mac back into the container if needed:
          docker compose cp ./backups/FinanceTrackerDb_full_20260101_120000.bak db:/var/opt/mssql/backup/
          docker compose cp ./backups/FinanceTrackerDb_log_20260101_120000.trn  db:/var/opt/mssql/backup/
   2. Stop the web app so it holds no connections:
          docker compose stop web
   3. Run one of the two options below in "make sql" (connected as sa).
   4. Start the app again:
          docker compose start web
   If the app uses the financetracker_app login (security.sql), run
   security.sql again after restoring on a different server; it
   re-links the database user to the login.

-- Option A: restore the full backup only
USE master;
ALTER DATABASE FinanceTrackerDb SET SINGLE_USER WITH ROLLBACK IMMEDIATE;  -- disconnect everyone
RESTORE DATABASE FinanceTrackerDb
    FROM DISK = N'/var/opt/mssql/backup/FinanceTrackerDb_full_20260101_120000.bak'
    WITH REPLACE, CHECKSUM, RECOVERY, STATS = 10;
ALTER DATABASE FinanceTrackerDb SET MULTI_USER;

-- Option B: restore the full backup, then the log backup taken after it
USE master;
ALTER DATABASE FinanceTrackerDb SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
RESTORE DATABASE FinanceTrackerDb
    FROM DISK = N'/var/opt/mssql/backup/FinanceTrackerDb_full_20260101_120000.bak'
    WITH REPLACE, CHECKSUM, NORECOVERY, STATS = 10;   -- NORECOVERY: more backups follow
RESTORE LOG FinanceTrackerDb
    FROM DISK = N'/var/opt/mssql/backup/FinanceTrackerDb_log_20260101_120000.trn'
    WITH CHECKSUM, RECOVERY;                          -- RECOVERY: bring the database online
ALTER DATABASE FinanceTrackerDb SET MULTI_USER;

   To see what a backup file contains before restoring it:
RESTORE HEADERONLY   FROM DISK = N'/var/opt/mssql/backup/FinanceTrackerDb_full_20260101_120000.bak';
RESTORE FILELISTONLY FROM DISK = N'/var/opt/mssql/backup/FinanceTrackerDb_full_20260101_120000.bak';
   ===================================================================== */
