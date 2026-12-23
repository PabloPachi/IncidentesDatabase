USE Psep;
GO
SET XACT_ABORT ON;
BEGIN TRANSACTION;

DROP INDEX IF EXISTS UX_Tickets_CreationRequest ON dbo.Tickets;
IF COL_LENGTH('dbo.Tickets','CreationRequestHash') IS NOT NULL
    ALTER TABLE dbo.Tickets DROP COLUMN CreationRequestHash;
IF COL_LENGTH('dbo.Tickets','CreationRequestId') IS NOT NULL
    ALTER TABLE dbo.Tickets DROP COLUMN CreationRequestId;

COMMIT TRANSACTION;
GO
