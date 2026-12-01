CREATE PROCEDURE dbo.SP_FIKON_ENFILEIRAR_CLIENTE
    @codcli numeric(12,0)
AS
/* script 35 - põe o cliente na fila FIKON_CAD_CLIENTE / FIKON_CAD_END_CLIENTE (chamada pela ApiAcal) */
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @codcli IS NULL OR @codcli <= 0
    BEGIN
        RAISERROR('Código de cliente inválido para a fila da FIKON.', 16, 1);
        RETURN;
    END

    IF NOT EXISTS (SELECT 1 FROM dbo.CAD_CLIENTE WHERE CODCLI = @codcli)
    BEGIN
        DECLARE @codtexto varchar(20) = CAST(@codcli AS varchar(20));
        RAISERROR('Cliente %s não existe no Gemco (CAD_CLIENTE).', 16, 1, @codtexto);
        RETURN;
    END

    DECLARE @agora datetime = GETDATE();

    BEGIN TRAN;

        -- Cliente: uma linha pendente por vez.
        IF NOT EXISTS (SELECT 1
                         FROM dbo.FIKON_CAD_CLIENTE WITH (UPDLOCK, HOLDLOCK)
                        WHERE CODCLI = @codcli AND STATUS = 'P')
        BEGIN
            INSERT INTO dbo.FIKON_CAD_CLIENTE (CODCLI, DTINCLUSAO, TIPO, STATUS)
            VALUES (@codcli, @agora, 'I', 'P');
        END

        -- Endereços: uma linha pendente por endereço da CAD_ENDCLI.
        INSERT INTO dbo.FIKON_CAD_END_CLIENTE (CODCLI, DTINCLUSAO, TIPO, STATUS, CODEND)
        SELECT e.CODCLI, @agora, 'I', 'P', e.CODEND
          FROM dbo.CAD_ENDCLI e
         WHERE e.CODCLI = @codcli
           AND NOT EXISTS (SELECT 1
                             FROM dbo.FIKON_CAD_END_CLIENTE f WITH (UPDLOCK, HOLDLOCK)
                            WHERE f.CODCLI = e.CODCLI AND f.CODEND = e.CODEND AND f.STATUS = 'P');

    COMMIT;
END
GO