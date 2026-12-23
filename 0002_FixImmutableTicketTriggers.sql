-- Corrige únicamente la detección de cambios de TicketId en los triggers existentes.
-- No reinstala reglas de estados antiguas ni sobrescribe las migraciones posteriores.
USE Psep;
GO
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
DECLARE @definition NVARCHAR(MAX)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.TR_ImageEvidences_ValidateTicket'));
IF CHARINDEX(N'IF UPDATE(TicketId)',@definition)>0
BEGIN
    -- OBJECT_DEFINITION puede devolver CREATE, CREATE OR ALTER o ALTER TRIGGER.
    DECLARE @triggerStart INT=CHARINDEX(N'TRIGGER',UPPER(@definition));
    SET @definition=N'ALTER '+SUBSTRING(@definition,@triggerStart,LEN(@definition));
    SET @definition=REPLACE(@definition,N'IF UPDATE(TicketId)',N'IF EXISTS
    (
        SELECT 1 FROM inserted i JOIN deleted d ON d.ImageEvidenceId=i.ImageEvidenceId
        WHERE i.TicketId<>d.TicketId
    )');
    EXEC sys.sp_executesql @definition;
END;
GO

DECLARE @definition NVARCHAR(MAX)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.TR_ErrorKnowledge_ValidateTicket'));
IF CHARINDEX(N'IF UPDATE(TicketId)',@definition)>0
BEGIN
    -- OBJECT_DEFINITION puede devolver CREATE, CREATE OR ALTER o ALTER TRIGGER.
    DECLARE @triggerStart INT=CHARINDEX(N'TRIGGER',UPPER(@definition));
    SET @definition=N'ALTER '+SUBSTRING(@definition,@triggerStart,LEN(@definition));
    SET @definition=REPLACE(@definition,N'IF UPDATE(TicketId)',N'IF EXISTS
    (
        SELECT 1 FROM inserted i JOIN deleted d ON d.ErrorKnowledgeId=i.ErrorKnowledgeId
        WHERE i.TicketId<>d.TicketId
    )');
    EXEC sys.sp_executesql @definition;
END;
GO
