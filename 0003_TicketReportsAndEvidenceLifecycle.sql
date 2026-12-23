-- Ejecutar después de 0002 en bases normalizadas existentes.
-- Convierte el reporte inicial a ErrorKnowledge y conserva los archivos de GridFS.
USE Psep;
GO
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET XACT_ABORT ON;
GO
BEGIN TRANSACTION;
GO
IF COL_LENGTH('dbo.ImageEvidences','UploadRequestHash') IS NULL
    ALTER TABLE dbo.ImageEvidences ADD UploadRequestHash CHAR(64) NULL;
GO
DISABLE TRIGGER dbo.TR_ErrorKnowledge_ValidateTicket ON dbo.ErrorKnowledge;
DISABLE TRIGGER dbo.TR_ImageEvidences_ValidateTicket ON dbo.ImageEvidences;
IF OBJECT_ID('dbo.CHK_ImageEvidences_KnowledgeAssociation','C') IS NOT NULL
    ALTER TABLE dbo.ImageEvidences DROP CONSTRAINT CHK_ImageEvidences_KnowledgeAssociation;

-- Use catalog codes, never assume their numeric IDs match a particular release.
IF EXISTS (SELECT 1 FROM dbo.EvidenceAssociationTypes WHERE Code='SOLUCION')
   AND NOT EXISTS (SELECT 1 FROM dbo.EvidenceAssociationTypes WHERE Code='RESOLUTION')
    UPDATE dbo.EvidenceAssociationTypes SET Code='RESOLUTION' WHERE Code='SOLUCION';
IF NOT EXISTS (SELECT 1 FROM dbo.EvidenceAssociationTypes WHERE Code='RESOLUTION')
BEGIN
    DECLARE @NextType int=(SELECT ISNULL(MAX(AssociationTypeId),0)+1 FROM dbo.EvidenceAssociationTypes);
    INSERT dbo.EvidenceAssociationTypes(AssociationTypeId,Code,Name) VALUES(@NextType,'RESOLUTION',N'Solución');
END;

-- Older installations had two descriptions. Preserve both when they differ.
IF COL_LENGTH('dbo.Tickets','Description') IS NOT NULL
BEGIN
    EXEC(N'
        UPDATE k SET TechnicalError=CASE
            WHEN NULLIF(LTRIM(RTRIM(k.TechnicalError)),N'''') IS NULL THEN t.Description
            ELSE N''Reporte inicial: ''+t.Description+NCHAR(10)+NCHAR(10)+N''Detalle técnico: ''+k.TechnicalError END
        FROM dbo.ErrorKnowledge k JOIN dbo.Tickets t ON t.TicketId=k.TicketId
        WHERE NULLIF(LTRIM(RTRIM(t.Description)),N'''') IS NOT NULL
            AND LTRIM(RTRIM(t.Description))<>LTRIM(RTRIM(k.TechnicalError));
        INSERT dbo.ErrorKnowledge(TicketId,TechnicalError,LoggedByUserId,LoggedAt)
        SELECT t.TicketId,COALESCE(NULLIF(LTRIM(RTRIM(t.Description)),N''''),t.Title),t.CreatedByUserId,t.CreatedAt
        FROM dbo.Tickets t WHERE NOT EXISTS(SELECT 1 FROM dbo.ErrorKnowledge k WHERE k.TicketId=t.TicketId);
        ALTER TABLE dbo.Tickets DROP COLUMN Description;
    ');
END
ELSE
BEGIN
    INSERT dbo.ErrorKnowledge(TicketId,TechnicalError,LoggedByUserId,LoggedAt)
    SELECT t.TicketId,t.Title,t.CreatedByUserId,t.CreatedAt
    FROM dbo.Tickets t WHERE NOT EXISTS(SELECT 1 FROM dbo.ErrorKnowledge k WHERE k.TicketId=t.TicketId);
END;
UPDATE e SET ErrorKnowledgeId=k.ErrorKnowledgeId
FROM dbo.ImageEvidences e JOIN dbo.ErrorKnowledge k ON k.TicketId=e.TicketId
WHERE e.ErrorKnowledgeId IS NULL;
UPDATE e SET AssociationTypeId=canonical.AssociationTypeId
FROM dbo.ImageEvidences e
JOIN dbo.EvidenceAssociationTypes old ON old.AssociationTypeId=e.AssociationTypeId
CROSS JOIN dbo.EvidenceAssociationTypes canonical
WHERE (old.Code='INITIAL_REPORT' AND canonical.Code='ERROR')
   OR (old.Code='SOLUCION' AND canonical.Code='RESOLUTION');
DELETE dbo.EvidenceAssociationTypes WHERE Code IN ('INITIAL_REPORT','SOLUCION');
ALTER TABLE dbo.ImageEvidences ALTER COLUMN ErrorKnowledgeId UNIQUEIDENTIFIER NOT NULL;
ENABLE TRIGGER dbo.TR_ErrorKnowledge_ValidateTicket ON dbo.ErrorKnowledge;
ENABLE TRIGGER dbo.TR_ImageEvidences_ValidateTicket ON dbo.ImageEvidences;
GO
CREATE OR ALTER TRIGGER dbo.TR_ImageEvidences_ValidateTicket
ON dbo.ImageEvidences
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF EXISTS (
        SELECT 1 FROM inserted i JOIN deleted d ON d.ImageEvidenceId=i.ImageEvidenceId
        WHERE i.TicketId<>d.TicketId OR i.ErrorKnowledgeId<>d.ErrorKnowledgeId OR i.AssociationTypeId<>d.AssociationTypeId
    )
        THROW 50017,N'El ticket, conocimiento y etapa de una evidencia son inmutables.',1;
    IF EXISTS (
        SELECT 1 FROM inserted i JOIN dbo.Tickets t ON t.TicketId=i.TicketId
        JOIN dbo.EvidenceAssociationTypes a ON a.AssociationTypeId=i.AssociationTypeId
        JOIN dbo.ErrorKnowledge k ON k.ErrorKnowledgeId=i.ErrorKnowledgeId AND k.TicketId=i.TicketId
        WHERE i.DeletedAt IS NULL AND (
            t.DeletedAt IS NOT NULL OR t.CurrentStatusId NOT IN (1,2)
            OR (t.CurrentStatusId=1 AND a.Code<>'ERROR')
            OR a.Code NOT IN ('ERROR','CAUSE','RESOLUTION')
            OR (a.Code='ERROR' AND NULLIF(LTRIM(RTRIM(k.TechnicalError)),N'') IS NULL)
            OR (a.Code='CAUSE' AND NULLIF(LTRIM(RTRIM(k.RootCause)),N'') IS NULL)
            OR (a.Code='RESOLUTION' AND NULLIF(LTRIM(RTRIM(k.ResolutionApplied)),N'') IS NULL)
        )
    )
        THROW 50010,N'La evidencia requiere una etapa documentada y un ticket editable; SOLICITUD solo admite ERROR.',1;
END
GO

CREATE OR ALTER TRIGGER dbo.TR_ErrorKnowledge_ValidateTicket
ON dbo.ErrorKnowledge
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF EXISTS (
        SELECT 1 FROM inserted i JOIN deleted d ON d.ErrorKnowledgeId=i.ErrorKnowledgeId
        WHERE i.TicketId<>d.TicketId
    )
        THROW 50018,N'TicketId de ErrorKnowledge es inmutable.',1;
    IF EXISTS (
        SELECT 1 FROM inserted i JOIN dbo.Tickets t ON t.TicketId=i.TicketId
        WHERE t.DeletedAt IS NOT NULL OR t.CurrentStatusId NOT IN (1,2)
            OR NULLIF(LTRIM(RTRIM(i.TechnicalError)),N'') IS NULL
            OR (t.CurrentStatusId=1 AND (NULLIF(LTRIM(RTRIM(i.RootCause)),N'') IS NOT NULL
                OR NULLIF(LTRIM(RTRIM(i.ResolutionApplied)),N'') IS NOT NULL))
    )
        THROW 50012,N'El reporte inicial requiere SOLICITUD; causa y solución requieren EN_PROCESO.',1;
END
GO

CREATE OR ALTER TRIGGER dbo.TR_ErrorKnowledge_PreserveInitialReport
ON dbo.ErrorKnowledge
INSTEAD OF DELETE
AS
BEGIN
    SET NOCOUNT ON;
    THROW 50019,N'El reporte técnico inicial no puede eliminarse por separado del incidente.',1;
END
GO

COMMIT TRANSACTION;
GO
