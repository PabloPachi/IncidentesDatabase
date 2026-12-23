USE Psep;

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- Catálogo de estados. Los valores son identificadores estables de dominio.
-- ============================================================================
IF OBJECT_ID(N'dbo.TicketStatus', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.TicketStatus
    (
        TicketStatusId TINYINT NOT NULL,
        Code            VARCHAR(30) NOT NULL,
        Name            NVARCHAR(50) NOT NULL,
        CONSTRAINT PK_TicketStatus PRIMARY KEY (TicketStatusId),
        CONSTRAINT UQ_TicketStatus_Code UNIQUE (Code)
    );

    INSERT dbo.TicketStatus (TicketStatusId, Code, Name) VALUES
        (1, 'SOLICITUD', N'Solicitud'),
        (2, 'EN_PROCESO', N'En proceso'),
        (3, 'RESUELTO', N'Resuelto'),
        (4, 'RECHAZADO', N'Rechazado'),
        (5, 'CERRADO', N'Cerrado'),
        (6, 'CANCELADO', N'Cancelado');
END
GO

-- ============================================================================
-- 1. TABLA PRINCIPAL: dbo.Tickets
-- ============================================================================

IF OBJECT_ID(N'dbo.Tickets', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.Tickets
    (
        TicketId            BIGINT IDENTITY(1, 1) NOT NULL,
        CodeTicket          VARCHAR(30) NOT NULL,
        Title               NVARCHAR(300) NOT NULL,

        CurrentStatusId     TINYINT NOT NULL
            CONSTRAINT DF_Tickets_CurrentStatusId DEFAULT 1,

        -- Rol: Solicitante (BD externa)
        CreatedByUserId     INT NOT NULL,
        CreatedAt           DATETIME2(3) NOT NULL
            CONSTRAINT DF_Tickets_CreatedAt DEFAULT SYSUTCDATETIME(),

        UpdatedAt           DATETIME2(3) NULL,
        DeletedByUserId     INT NULL,
        DeletedAt           DATETIME2(3) NULL,

        CONSTRAINT PK_Tickets PRIMARY KEY CLUSTERED (TicketId),
        CONSTRAINT UQ_Tickets_CodeTicket UNIQUE NONCLUSTERED (CodeTicket),
        CONSTRAINT FK_Tickets_TicketStatus FOREIGN KEY (CurrentStatusId)
            REFERENCES dbo.TicketStatus (TicketStatusId),
        CONSTRAINT CHK_Tickets_DeleteAudit CHECK (
            (DeletedByUserId IS NULL AND DeletedAt IS NULL) OR
            (DeletedByUserId IS NOT NULL AND DeletedAt IS NOT NULL)
        )
    );

    -- Cola de trabajo para Administradores (tickets nuevos pendientes de filtro)
    CREATE NONCLUSTERED INDEX IX_Tickets_Admin_Queue 
    ON dbo.Tickets (CreatedAt ASC)
    INCLUDE (CodeTicket, Title, CreatedByUserId)
    WHERE CurrentStatusId = 1 AND DeletedAt IS NULL;

    -- Consultas de tickets propios para Solicitantes
    CREATE NONCLUSTERED INDEX IX_Tickets_CreatedByUserId
    ON dbo.Tickets (CreatedByUserId, CreatedAt DESC)
    INCLUDE (CodeTicket, CurrentStatusId, Title)
    WHERE DeletedAt IS NULL;
END
GO

-- ============================================================================
-- 2. Catálogo de transiciones de estado permitidas
-- ============================================================================
IF OBJECT_ID(N'dbo.TicketStatusTransition', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.TicketStatusTransition
    (
        FromStatusId TINYINT NOT NULL,
        ToStatusId   TINYINT NOT NULL,
        CONSTRAINT PK_TicketStatusTransition PRIMARY KEY (FromStatusId, ToStatusId),
        CONSTRAINT FK_TST_From FOREIGN KEY (FromStatusId)
            REFERENCES dbo.TicketStatus (TicketStatusId),
        CONSTRAINT FK_TST_To FOREIGN KEY (ToStatusId)
            REFERENCES dbo.TicketStatus (TicketStatusId),
        CONSTRAINT CHK_TST_NotSameStatus CHECK (FromStatusId <> ToStatusId)
    );

    INSERT dbo.TicketStatusTransition (FromStatusId, ToStatusId) VALUES
        (1, 2), (1, 4), (1, 6),
        (2, 3), (2, 6),
        (3, 2), (3, 5),
        (4, 1);
END
GO

-- ============================================================================
-- 3. TABLA: dbo.TicketStatusHistory (Auditoría de cambios de estado)
-- ============================================================================
IF OBJECT_ID(N'dbo.TicketStatusHistory', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.TicketStatusHistory
    (
        HistoryId           BIGINT IDENTITY(1, 1) NOT NULL,
        TicketId            BIGINT NOT NULL,
        PreviousStatusId    TINYINT NULL,
        NewStatusId         TINYINT NOT NULL,
        
        -- ID del usuario que ejecutó la transición (Solicitante, Admin o Dev)
        ChangedByUserId     INT NOT NULL,
        Comment             NVARCHAR(1000) NULL,
        ChangedAt           DATETIME2(3) NOT NULL
            CONSTRAINT DF_TicketStatusHistory_ChangedAt DEFAULT SYSUTCDATETIME(),

        CONSTRAINT PK_TicketStatusHistory PRIMARY KEY CLUSTERED (HistoryId),
        CONSTRAINT FK_TicketStatusHistory_Tickets_TicketId
            FOREIGN KEY (TicketId)
            REFERENCES dbo.Tickets (TicketId)
            ON DELETE NO ACTION,
        CONSTRAINT FK_TicketStatusHistory_PreviousStatus FOREIGN KEY (PreviousStatusId)
            REFERENCES dbo.TicketStatus (TicketStatusId),
        CONSTRAINT FK_TicketStatusHistory_NewStatus FOREIGN KEY (NewStatusId)
            REFERENCES dbo.TicketStatus (TicketStatusId),
        CONSTRAINT CHK_TSH_InitialIsSolicitud CHECK (
            PreviousStatusId IS NOT NULL OR NewStatusId = 1
        ),
        CONSTRAINT FK_TSH_ValidTransition
            FOREIGN KEY (PreviousStatusId, NewStatusId)
            REFERENCES dbo.TicketStatusTransition (FromStatusId, ToStatusId)
    );

    CREATE NONCLUSTERED INDEX IX_TicketStatusHistory_TicketId 
    ON dbo.TicketStatusHistory (TicketId, HistoryId DESC);

    CREATE UNIQUE NONCLUSTERED INDEX UX_TSH_OneInitialPerTicket
    ON dbo.TicketStatusHistory (TicketId)
    WHERE PreviousStatusId IS NULL;
END
GO

CREATE OR ALTER TRIGGER dbo.TR_TicketStatusHistory_AppendOnly
ON dbo.TicketStatusHistory
INSTEAD OF UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ;THROW 50014, N'El historial de estados es de solo inserción.', 1;
END
GO

-- ============================================================================
-- 4. TABLA: dbo.TicketAssignments (Historial de asignaciones)
-- ============================================================================
IF OBJECT_ID(N'dbo.TicketAssignments', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.TicketAssignments
    (
        AssignmentId  BIGINT IDENTITY(1, 1) NOT NULL,
        TicketId      BIGINT NOT NULL,
        DeveloperId   INT NOT NULL,
        AssignedByUserId INT NULL,
        AssignedAt    DATETIME2(3) NOT NULL
            CONSTRAINT DF_TicketAssignments_AssignedAt DEFAULT SYSUTCDATETIME(),
        UnassignedAt  DATETIME2(3) NULL,

        CONSTRAINT PK_TicketAssignments PRIMARY KEY CLUSTERED (AssignmentId),
        CONSTRAINT FK_TicketAssignments_Tickets_TicketId
            FOREIGN KEY (TicketId)
            REFERENCES dbo.Tickets (TicketId)
            ON DELETE NO ACTION,
        CONSTRAINT CHK_TicketAssignments_Dates CHECK (
            UnassignedAt IS NULL OR UnassignedAt >= AssignedAt
        )
    );

    CREATE UNIQUE NONCLUSTERED INDEX UX_TicketAssignments_Active
    ON dbo.TicketAssignments (TicketId)
    WHERE UnassignedAt IS NULL;

    CREATE NONCLUSTERED INDEX IX_TicketAssignments_DevQueue
    ON dbo.TicketAssignments (DeveloperId, AssignedAt)
    INCLUDE (TicketId)
    WHERE UnassignedAt IS NULL;
END
GO

CREATE OR ALTER TRIGGER dbo.TR_TicketAssignments_AppendOnly
ON dbo.TicketAssignments
INSTEAD OF UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF EXISTS
    (
        SELECT 1
        FROM inserted AS i
        INNER JOIN deleted AS d
            ON d.AssignmentId = i.AssignmentId
        WHERE EXISTS
        (
            SELECT i.TicketId, i.DeveloperId, i.AssignedAt
            EXCEPT
            SELECT d.TicketId, d.DeveloperId, d.AssignedAt
        )
    )
    BEGIN
        ;THROW 50015, N'Solo UnassignedAt puede modificarse en una asignación.', 1;
    END;

    IF EXISTS
    (
        SELECT 1
        FROM deleted AS d
        WHERE NOT EXISTS
        (
            SELECT 1
            FROM inserted AS i
            WHERE i.AssignmentId = d.AssignmentId
        )
    )
    BEGIN
        ;THROW 50016, N'El historial de asignaciones no admite eliminaciones.', 1;
    END;

    UPDATE a
    SET UnassignedAt = i.UnassignedAt
    FROM dbo.TicketAssignments AS a
    INNER JOIN inserted AS i
        ON i.AssignmentId = a.AssignmentId;
END
GO

CREATE OR ALTER TRIGGER dbo.TR_TicketAssignments_ValidateTicketStatus
ON dbo.TicketAssignments
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF EXISTS
    (
        SELECT 1
        FROM inserted AS i
        INNER JOIN dbo.Tickets AS t
            ON t.TicketId = i.TicketId
        WHERE (t.DeletedAt IS NOT NULL AND i.UnassignedAt IS NULL)
           OR (i.UnassignedAt IS NULL AND t.CurrentStatusId NOT IN (2, 3))
    )
    BEGIN
        ;THROW 50002, N'Solo se puede asignar un ticket EN_PROCESO o RESUELTO.', 1;
    END;
END
GO

-- ============================================================================
-- 5. Catálogo de tipos de asociación de evidencias
-- ============================================================================
IF OBJECT_ID(N'dbo.EvidenceAssociationTypes', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.EvidenceAssociationTypes
    (
        AssociationTypeId TINYINT NOT NULL,
        Code              VARCHAR(20) NOT NULL,
        Name              NVARCHAR(50) NOT NULL,

        CONSTRAINT PK_EvidenceAssociationTypes PRIMARY KEY (AssociationTypeId),
        CONSTRAINT UQ_EvidenceAssociationTypes_Code UNIQUE (Code)
    );

    INSERT dbo.EvidenceAssociationTypes (AssociationTypeId, Code, Name) VALUES
        (1, 'ERROR', N'Error'),
        (2, 'CAUSE', N'Causa'),
        (3, 'RESOLUTION', N'Solución');
END
GO

-- ============================================================================
-- 6. TABLA: dbo.ErrorKnowledge (Base técnica gestionada por Desarrolladores)
-- ============================================================================
IF OBJECT_ID(N'dbo.ErrorKnowledge', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.ErrorKnowledge 
    (
        ErrorKnowledgeId    UNIQUEIDENTIFIER NOT NULL
            CONSTRAINT DF_ErrorKnowledge_ErrorKnowledgeId DEFAULT NEWSEQUENTIALID(),

        TicketId            BIGINT NOT NULL,
        TechnicalError      NVARCHAR(MAX) NOT NULL,
        RootCause           NVARCHAR(MAX) NULL,
        ResolutionApplied   NVARCHAR(MAX) NULL,

        -- Desarrollador responsable de la documentación
        LoggedByUserId      INT NOT NULL,
        LoggedAt            DATETIME2(3) NOT NULL
            CONSTRAINT DF_ErrorKnowledge_LoggedAt DEFAULT SYSUTCDATETIME(),

        LastModifiedByUserId INT NULL,
        LastModifiedAt       DATETIME2(3) NULL,

        CONSTRAINT PK_ErrorKnowledge PRIMARY KEY CLUSTERED (ErrorKnowledgeId),
        CONSTRAINT UQ_ErrorKnowledge_TicketId UNIQUE NONCLUSTERED (TicketId),
        CONSTRAINT UQ_ErrorKnowledge_Id_Ticket UNIQUE NONCLUSTERED
            (ErrorKnowledgeId, TicketId),

        CONSTRAINT FK_ErrorKnowledge_Tickets_TicketId
            FOREIGN KEY (TicketId)
            REFERENCES dbo.Tickets (TicketId)
            ON DELETE NO ACTION,
        CONSTRAINT CHK_ErrorKnowledge_ModificationAudit CHECK (
            (LastModifiedByUserId IS NULL AND LastModifiedAt IS NULL) OR
            (LastModifiedByUserId IS NOT NULL AND LastModifiedAt IS NOT NULL)
        )
    );
END
GO

-- ============================================================================
-- 7. TABLA: dbo.ImageEvidences (Adjuntos en MongoDB GridFS)
-- ============================================================================
IF OBJECT_ID(N'dbo.ImageEvidences', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.ImageEvidences 
    (
        ImageEvidenceId     UNIQUEIDENTIFIER NOT NULL
            CONSTRAINT DF_ImageEvidences_ImageEvidenceId DEFAULT NEWSEQUENTIALID(),

        TicketId            BIGINT NOT NULL,
        ErrorKnowledgeId    UNIQUEIDENTIFIER NOT NULL,
        CreatedByUserId     INT NOT NULL,

        UploadRequestHash   CHAR(64) NULL,
        GridFsFileId        CHAR(24) NOT NULL,
        FileName            NVARCHAR(255) NOT NULL,
        MimeType            VARCHAR(100) NOT NULL,
        AssociationTypeId   TINYINT NOT NULL,

        DeletedByUserId     INT NULL,
        DeletedAt           DATETIME2(3) NULL,
        UploadedAt          DATETIME2(3) NOT NULL
            CONSTRAINT DF_ImageEvidences_UploadedAt DEFAULT SYSUTCDATETIME(),

        CONSTRAINT PK_ImageEvidences PRIMARY KEY CLUSTERED (ImageEvidenceId),

        CONSTRAINT FK_ImageEvidences_Tickets_TicketId
            FOREIGN KEY (TicketId)
            REFERENCES dbo.Tickets (TicketId)
            ON DELETE NO ACTION,

        CONSTRAINT FK_ImageEvidences_ErrorKnowledge_Ticket
            FOREIGN KEY (ErrorKnowledgeId, TicketId)
            REFERENCES dbo.ErrorKnowledge (ErrorKnowledgeId, TicketId)
            ON DELETE NO ACTION,

        CONSTRAINT FK_ImageEvidences_AssociationType
            FOREIGN KEY (AssociationTypeId)
            REFERENCES dbo.EvidenceAssociationTypes (AssociationTypeId),

        CONSTRAINT UQ_ImageEvidences_GridFsFileId UNIQUE (GridFsFileId),

        CONSTRAINT CHK_ImageEvidences_DeleteAudit CHECK (
            (DeletedByUserId IS NULL AND DeletedAt IS NULL) OR
            (DeletedByUserId IS NOT NULL AND DeletedAt IS NOT NULL)
        )
    );

    CREATE NONCLUSTERED INDEX IX_ImageEvidences_TicketId_Active
    ON dbo.ImageEvidences (TicketId, AssociationTypeId)
    INCLUDE (GridFsFileId, FileName, MimeType)
    WHERE DeletedAt IS NULL;
END
GO

-- ============================================================================
-- 9. Validaciones de conocimiento, evidencias y sincronización de estado
-- ============================================================================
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

CREATE OR ALTER TRIGGER dbo.TR_TicketStatusHistory_SyncCurrentStatus
ON dbo.TicketStatusHistory
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF EXISTS
    (
        SELECT 1
        FROM inserted AS i
        INNER JOIN dbo.Tickets AS t
            ON t.TicketId = i.TicketId
        WHERE t.DeletedAt IS NOT NULL
    )
    BEGIN
        ;THROW 50006, N'No se puede cambiar el estado de un ticket eliminado.', 1;
    END;

    IF EXISTS
    (
        SELECT 1
        FROM inserted AS i
        WHERE i.PreviousStatusId IS NOT NULL
          AND NOT EXISTS
          (
              SELECT 1
              FROM dbo.TicketStatusHistory AS h
              WHERE h.HistoryId =
              (
                  SELECT MAX(h2.HistoryId)
                  FROM dbo.TicketStatusHistory AS h2
                  WHERE h2.TicketId = i.TicketId
                    AND h2.HistoryId < i.HistoryId
              )
                AND h.NewStatusId = i.PreviousStatusId
          )
    )
    BEGIN
        ;THROW 50001, N'PreviousStatusId no coincide con el estado anterior del ticket.', 1;
    END;

    ;WITH LatestHistory AS
    (
        SELECT TicketId, NewStatusId,
               ROW_NUMBER() OVER (
                   PARTITION BY TicketId
                   ORDER BY HistoryId DESC
               ) AS RowNumber
        FROM dbo.TicketStatusHistory
        WHERE TicketId IN (SELECT TicketId FROM inserted)
    )
    UPDATE t
    SET t.CurrentStatusId = h.NewStatusId,
        t.UpdatedAt = SYSUTCDATETIME()
    FROM dbo.Tickets AS t
    INNER JOIN LatestHistory AS h
        ON h.TicketId = t.TicketId
       AND h.RowNumber = 1
    WHERE t.CurrentStatusId <> h.NewStatusId;

    UPDATE a
    SET a.UnassignedAt = SYSUTCDATETIME()
    FROM dbo.TicketAssignments AS a
    INNER JOIN inserted AS i
        ON i.TicketId = a.TicketId
    WHERE i.NewStatusId IN (4, 5, 6)
      AND a.UnassignedAt IS NULL;
END
GO

CREATE OR ALTER TRIGGER dbo.TR_Tickets_ProtectCurrentStatus
ON dbo.Tickets
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF UPDATE(CurrentStatusId)
       AND EXISTS
       (
           SELECT 1
           FROM inserted AS i
           INNER JOIN deleted AS d
               ON d.TicketId = i.TicketId
           WHERE i.CurrentStatusId <> d.CurrentStatusId
       )
       AND ISNULL(TRY_CONVERT(INT, SESSION_CONTEXT(N'AllowStatusProjection')), 0) <> 1
    BEGIN
        ;THROW 50007, N'CurrentStatusId solo puede cambiar mediante dbo.usp_TicketTransition.', 1;
    END;
END
GO

CREATE OR ALTER TRIGGER dbo.TR_Tickets_ProtectDeleteAudit
ON dbo.Tickets
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF (UPDATE(DeletedAt) OR UPDATE(DeletedByUserId))
       AND EXISTS
       (
           SELECT 1
           FROM inserted AS i
           INNER JOIN deleted AS d
               ON d.TicketId = i.TicketId
           WHERE (i.DeletedAt <> d.DeletedAt OR (i.DeletedAt IS NULL AND d.DeletedAt IS NOT NULL) OR (i.DeletedAt IS NOT NULL AND d.DeletedAt IS NULL)
               OR i.DeletedByUserId <> d.DeletedByUserId OR (i.DeletedByUserId IS NULL AND d.DeletedByUserId IS NOT NULL) OR (i.DeletedByUserId IS NOT NULL AND d.DeletedByUserId IS NULL))
       )
       AND ISNULL(TRY_CONVERT(INT, SESSION_CONTEXT(N'AllowDeleteProjection')), 0) <> 1
    BEGIN
        ;THROW 50013, N'DeletedAt y DeletedByUserId solo pueden cambiar mediante dbo.usp_DeleteTicket.', 1;
    END;
END
GO

-- Cada ticket comienza con una entrada de historial para que CurrentStatusId
-- nunca carezca de una transición correspondiente.
CREATE OR ALTER TRIGGER dbo.TR_Tickets_CreateInitialStatusHistory
ON dbo.Tickets
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    INSERT dbo.TicketStatusHistory
        (TicketId, PreviousStatusId, NewStatusId, ChangedByUserId, Comment)
    SELECT TicketId, NULL, CurrentStatusId, CreatedByUserId, N'Creación del ticket'
    FROM inserted;
END
GO

-- Las transiciones de producción deben usar este procedimiento para serializar
-- cambios concurrentes sobre el mismo ticket.
CREATE OR ALTER PROCEDURE dbo.usp_TicketTransition
    @TicketId       BIGINT,
    @NewStatusId    TINYINT,
    @ChangedByUserId INT,
    @Comment        NVARCHAR(1000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRANSACTION;

    DECLARE @CurrentStatusId TINYINT;

    SELECT @CurrentStatusId = CurrentStatusId
    FROM dbo.Tickets WITH (UPDLOCK, HOLDLOCK)
    WHERE TicketId = @TicketId
      AND DeletedAt IS NULL;

    IF @CurrentStatusId IS NULL
    BEGIN
        ROLLBACK TRANSACTION;
        THROW 50003, N'El ticket no existe o fue eliminado.', 1;
    END;

    IF NOT EXISTS
    (
        SELECT 1
        FROM dbo.TicketStatusTransition
        WHERE FromStatusId = @CurrentStatusId
          AND ToStatusId = @NewStatusId
    )
    BEGIN
        ROLLBACK TRANSACTION;
        THROW 50004, N'Transición de estado no permitida.', 1;
    END;

    BEGIN TRY
        EXEC sys.sp_set_session_context
            @key = N'AllowStatusProjection',
            @value = 1;

        INSERT dbo.TicketStatusHistory
            (TicketId, PreviousStatusId, NewStatusId, ChangedByUserId, Comment)
        VALUES
            (@TicketId, @CurrentStatusId, @NewStatusId, @ChangedByUserId, @Comment);

        EXEC sys.sp_set_session_context
            @key = N'AllowStatusProjection',
            @value = NULL;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context
            @key = N'AllowStatusProjection',
            @value = NULL;
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_TicketAssign
    @TicketId    BIGINT,
    @DeveloperId INT,
    @AssignedByUserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRANSACTION;

    IF NOT EXISTS
    (
        SELECT 1
        FROM dbo.Tickets WITH (UPDLOCK, HOLDLOCK)
        WHERE TicketId = @TicketId
          AND DeletedAt IS NULL
          AND CurrentStatusId IN (2, 3)
    )
    BEGIN
        ROLLBACK TRANSACTION;
        THROW 50008, N'El ticket no existe, fue eliminado o no admite asignaciones.', 1;
    END;

    UPDATE dbo.TicketAssignments
    SET UnassignedAt = SYSUTCDATETIME()
    WHERE TicketId = @TicketId
      AND UnassignedAt IS NULL
      AND DeveloperId <> @DeveloperId;

    IF EXISTS
    (
        SELECT 1
        FROM dbo.TicketAssignments
        WHERE TicketId = @TicketId
          AND DeveloperId = @DeveloperId
          AND UnassignedAt IS NULL
    )
    BEGIN
        COMMIT TRANSACTION;
        RETURN;
    END;

    INSERT dbo.TicketAssignments (TicketId, DeveloperId, AssignedByUserId)
    VALUES (@TicketId, @DeveloperId, @AssignedByUserId);

    COMMIT TRANSACTION;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_DeleteTicket
    @TicketId       BIGINT,
    @DeletedByUserId INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRANSACTION;

    IF NOT EXISTS
    (
        SELECT 1
        FROM dbo.Tickets WITH (UPDLOCK, HOLDLOCK)
        WHERE TicketId = @TicketId
          AND DeletedAt IS NULL
    )
    BEGIN
        ROLLBACK TRANSACTION;
        THROW 50009, N'El ticket no existe o ya fue eliminado.', 1;
    END;

    BEGIN TRY
        EXEC sys.sp_set_session_context
            @key = N'AllowDeleteProjection',
            @value = 1;

        UPDATE dbo.TicketAssignments
        SET UnassignedAt = SYSUTCDATETIME()
        WHERE TicketId = @TicketId
          AND UnassignedAt IS NULL;

        UPDATE dbo.Tickets
        SET DeletedByUserId = @DeletedByUserId,
            DeletedAt = SYSUTCDATETIME(),
            UpdatedAt = SYSUTCDATETIME()
        WHERE TicketId = @TicketId;

        EXEC sys.sp_set_session_context
            @key = N'AllowDeleteProjection',
            @value = NULL;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context
            @key = N'AllowDeleteProjection',
            @value = NULL;
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END
GO

