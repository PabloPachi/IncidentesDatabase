IF COL_LENGTH(N'dbo.TicketAssignments', N'AssignedByUserId') IS NULL
    ALTER TABLE dbo.TicketAssignments ADD AssignedByUserId INT NULL;
GO

IF OBJECT_ID(N'dbo.TicketDocumentationHistory', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.TicketDocumentationHistory
    (
        DocumentationHistoryId BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_TicketDocumentationHistory PRIMARY KEY,
        ErrorKnowledgeId UNIQUEIDENTIFIER NOT NULL,
        StageCode VARCHAR(12) NOT NULL,
        ChangedByUserId INT NOT NULL,
        ChangedAt DATETIME2(3) NOT NULL CONSTRAINT DF_TicketDocumentationHistory_ChangedAt DEFAULT SYSUTCDATETIME(),
        IsHistoricalApproximation BIT NOT NULL CONSTRAINT DF_TicketDocumentationHistory_Approximation DEFAULT 0,
        CONSTRAINT FK_TicketDocumentationHistory_Knowledge FOREIGN KEY (ErrorKnowledgeId) REFERENCES dbo.ErrorKnowledge(ErrorKnowledgeId),
        CONSTRAINT CK_TicketDocumentationHistory_Stage CHECK (StageCode IN ('ERROR','CAUSE','RESOLUTION'))
    );
    CREATE INDEX IX_TicketDocumentationHistory_Knowledge ON dbo.TicketDocumentationHistory(ErrorKnowledgeId, StageCode, DocumentationHistoryId DESC);
END;
GO

CREATE OR ALTER TRIGGER dbo.TR_TicketDocumentationHistory_AppendOnly
ON dbo.TicketDocumentationHistory
INSTEAD OF UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    THROW 50101, N'El historial de documentación es de solo inserción.', 1;
END;
GO

INSERT dbo.TicketDocumentationHistory(ErrorKnowledgeId,StageCode,ChangedByUserId,ChangedAt)
SELECT k.ErrorKnowledgeId,'ERROR',k.LoggedByUserId,k.LoggedAt
FROM dbo.ErrorKnowledge k
WHERE NOT EXISTS (SELECT 1 FROM dbo.TicketDocumentationHistory h WHERE h.ErrorKnowledgeId=k.ErrorKnowledgeId AND h.StageCode='ERROR');

INSERT dbo.TicketDocumentationHistory(ErrorKnowledgeId,StageCode,ChangedByUserId,ChangedAt,IsHistoricalApproximation)
SELECT k.ErrorKnowledgeId,s.StageCode,COALESCE(k.LastModifiedByUserId,k.LoggedByUserId),COALESCE(k.LastModifiedAt,k.LoggedAt),1
FROM dbo.ErrorKnowledge k
CROSS APPLY (VALUES ('CAUSE',k.RootCause),('RESOLUTION',k.ResolutionApplied)) s(StageCode,Value)
WHERE NULLIF(LTRIM(RTRIM(s.Value)),N'') IS NOT NULL
AND NOT EXISTS (SELECT 1 FROM dbo.TicketDocumentationHistory h WHERE h.ErrorKnowledgeId=k.ErrorKnowledgeId AND h.StageCode=s.StageCode);
GO

CREATE OR ALTER PROCEDURE dbo.usp_TicketAssign
    @TicketId BIGINT,
    @DeveloperId INT,
    @AssignedByUserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRANSACTION;
    IF NOT EXISTS (SELECT 1 FROM dbo.Tickets WITH (UPDLOCK,HOLDLOCK) WHERE TicketId=@TicketId AND DeletedAt IS NULL AND CurrentStatusId IN (2,3))
    BEGIN ROLLBACK; THROW 50008,N'El ticket no existe, fue eliminado o no admite asignaciones.',1; END;
    UPDATE dbo.TicketAssignments SET UnassignedAt=SYSUTCDATETIME()
    WHERE TicketId=@TicketId AND UnassignedAt IS NULL AND DeveloperId<>@DeveloperId;
    IF EXISTS (SELECT 1 FROM dbo.TicketAssignments WHERE TicketId=@TicketId AND DeveloperId=@DeveloperId AND UnassignedAt IS NULL)
    BEGIN COMMIT; RETURN; END;
    INSERT dbo.TicketAssignments(TicketId,DeveloperId,AssignedByUserId) VALUES(@TicketId,@DeveloperId,@AssignedByUserId);
    COMMIT;
END;
GO
