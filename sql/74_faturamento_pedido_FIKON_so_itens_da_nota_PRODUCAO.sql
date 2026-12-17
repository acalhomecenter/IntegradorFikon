/*
  74 - Faturamento de pedido FIKON: a nota do Gemco leva só os itens que estão na NF-e da FIKON  -  17/12/2026
  Base: PRODUÇÃO (SQLPROD), banco dbgemco. Testado antes no DEV (DB-TREINO), com as mesmas procedures (mesmo hash).

  Problema (pedido 14442620, filial 9): na FIKON a NF-e 22/2 saiu só com o item 2, mas no Gemco a nota entrou com os
  dois itens e o pedido ficou faturado. O cursor CR_INSERE_ITENS da SP_FIKON_INTEGRA_MOV_ITSAIDA pega todos os itens
  liberados do pedido Gemco (STATUS 5, FLLIBFAT S, TPPED R/P, FILORIG = filial), sem olhar quais estão na NF-e.

  O que muda (o IntegradorFikon novo passa a lista; sem ela, tudo continua como antes):
    SP_FIKON_INTEGRA_MOV_SAIDA   : novo parâmetro opcional @coditprods (CODITPROD da NF-e, separados por vírgula),
                                   repassado para a SP_FIKON_INTEGRA_MOV_ITSAIDA.
    SP_FIKON_INTEGRA_MOV_ITSAIDA : novo parâmetro opcional @coditprods; o cursor só pega os itens dessa lista; com a lista,
                                   VLMERCAD e VLDESCITEM da nota passam a ser os dos itens desta nota (o VLTOTAL já era).
  Item que não está na nota continua STATUS 5 e o pedido fica 8 / FATURADO PARCIAL (regra que já existe na proc).

  Confere a versão (hash) de cada proc, guarda as cópias _BKP74 e só altera se cada trecho for achado uma vez.
  Ordem: primeiro a ITSAIDA (parâmetro opcional), depois a SAIDA (que passa a repassar o parâmetro).
  Como rodar: no SSMS, conectado na PRODUÇÃO, banco dbgemco, executar o script INTEIRO (F5).
  Para voltar atrás: abrir as cópias _BKP74, trocar o nome pelo original e executar como ALTER.
*/
SET NOCOUNT ON;
GO

/* ========================= 1) SP_FIKON_INTEGRA_MOV_ITSAIDA ========================= */
DECLARE @crlf nvarchar(2) = NCHAR(13) + NCHAR(10);
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_INTEGRA_MOV_ITSAIDA'));
DECLARE @de1 nvarchar(max) = N' @estado varchar(2)' + @crlf + @crlf + N'as';
DECLARE @para1 nvarchar(max) = N' @estado varchar(2),' + @crlf
    + N' @coditprods varchar(max) = NULL   -- script 74: CODITPROD da NF-e da FIKON, separados por virgula; NULL = todos os liberados (como antes)'
    + @crlf + @crlf + N'as';
DECLARE @de2 nvarchar(max) = N'  and MOV_ITPED.STATUS=5' + @crlf + N' order by mov_itped.ITEM';
DECLARE @para2 nvarchar(max) = N'  and MOV_ITPED.STATUS=5' + @crlf
    + N'  -- script 74: so os produtos que estao na NF-e da FIKON (o item fora dela continua STATUS 5)' + @crlf
    + N'  and (@coditprods is null or '','' + replace(@coditprods, '' '', '''') + '','' like ''%,'' + convert(varchar(12), MOV_ITPED.CODITPROD) + '',%'')' + @crlf
    + N' order by mov_itped.ITEM';
DECLARE @de3 nvarchar(max) = N' UPDATE MOV_SAIDA SET VLtotal= @totalPedido, PESO = @totalPeso, PESOLIQ = @totalPeso where numnota=@numnota and numpedven=@numpedven and serie=@serie';
DECLARE @para3 nvarchar(max) = @de3 + @crlf + @crlf
    + N' -- script 74: nota com parte dos itens do pedido (NF-e da FIKON): mercadoria e desconto pelos itens desta nota' + @crlf
    + N' if @coditprods is not null' + @crlf
    + N'    UPDATE MOV_SAIDA SET' + @crlf
    + N'           VLMERCAD   = (Select sum(VLTOTITEM) from mov_itped where numpedven=@numpedven and CODFIL = @codfil and TIPOPED = 0' + @crlf
    + N'                           and NUMNOTA = @numnota and DTNOTA = @dtnota and STATUS = 6 and FILORIG = @filorig),' + @crlf
    + N'           VLDESCITEM = (Select sum(VLDESCITEM) from mov_itped where numpedven=@numpedven and CODFIL = @codfil and TIPOPED = 0' + @crlf
    + N'                           and NUMNOTA = @numnota and DTNOTA = @dtnota and STATUS = 6 and FILORIG = @filorig)' + @crlf
    + N'     where numnota=@numnota and numpedven=@numpedven and serie=@serie';
DECLARE @sql nvarchar(max);

IF CHARINDEX(N'script 74', ISNULL(@def, N'')) > 0
    PRINT 'SP_FIKON_INTEGRA_MOV_ITSAIDA ja esta na versao do script 74. Nada a fazer.';
ELSE IF @def IS NULL
     OR HASHBYTES('SHA2_256', @def) <> 0xC574DC32F479CC8203E3F6E34250624374D6C9086DC19CE151B6A3A4C0D64DA3
     OR (LEN(@def) - LEN(REPLACE(@def, @de1, N''))) / LEN(@de1) <> 1
     OR (LEN(@def) - LEN(REPLACE(@def, @de2, N''))) / LEN(@de2) <> 1
     OR (LEN(@def) - LEN(REPLACE(@def, @de3, N''))) / LEN(@de3) <> 1
    RAISERROR('Nada foi alterado na SP_FIKON_INTEGRA_MOV_ITSAIDA: versao diferente da esperada.', 16, 1);
ELSE
BEGIN
    IF OBJECT_ID('dbo.SP_FIKON_INTEGRA_MOV_ITSAIDA_BKP74') IS NULL
    BEGIN
        SET @sql = REPLACE(@def, N'[dbo].[SP_FIKON_INTEGRA_MOV_ITSAIDA]', N'[dbo].[SP_FIKON_INTEGRA_MOV_ITSAIDA_BKP74]');
        EXEC sys.sp_executesql @sql;
    END
    IF OBJECT_ID('dbo.SP_FIKON_INTEGRA_MOV_ITSAIDA_BKP74') IS NULL
        RAISERROR('Nao foi possivel guardar a copia SP_FIKON_INTEGRA_MOV_ITSAIDA_BKP74. Nada foi alterado.', 16, 1);
    ELSE
    BEGIN
        SET @sql = REPLACE(REPLACE(REPLACE(@def, @de1, @para1), @de2, @para2), @de3, @para3);
        SET @sql = STUFF(@sql, CHARINDEX(N'CREATE', @sql), LEN(N'CREATE'), N'ALTER');
        EXEC sys.sp_executesql @sql;
        PRINT 'SP_FIKON_INTEGRA_MOV_ITSAIDA alterada (script 74). Copia: SP_FIKON_INTEGRA_MOV_ITSAIDA_BKP74.';
    END
END
GO

/* ========================= 2) SP_FIKON_INTEGRA_MOV_SAIDA ========================= */
DECLARE @crlf nvarchar(2) = NCHAR(13) + NCHAR(10);
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_INTEGRA_MOV_SAIDA'));
DECLARE @de1 nvarchar(max) = N'@hrhora datetime ' + @crlf + @crlf + N' as';
DECLARE @para1 nvarchar(max) = N'@hrhora datetime ,' + @crlf
    + N'@coditprods varchar(max) = NULL   -- script 74: CODITPROD da NF-e da FIKON, separados por virgula; NULL = todos os liberados (como antes)'
    + @crlf + @crlf + N' as';
DECLARE @de2 nvarchar(max) = N'exec SP_FIKON_INTEGRA_MOV_ITSAIDA @numpedven, @numnota,@serie,@codfil ,@codcli,@hrhora, @estado';
DECLARE @para2 nvarchar(max) = @de2 + N', @coditprods   -- script 74';
DECLARE @sql nvarchar(max);

IF CHARINDEX(N'script 74', ISNULL(@def, N'')) > 0
    PRINT 'SP_FIKON_INTEGRA_MOV_SAIDA ja esta na versao do script 74. Nada a fazer.';
ELSE IF CHARINDEX(N'script 74', ISNULL(OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_INTEGRA_MOV_ITSAIDA')), N'')) = 0
    RAISERROR('A SP_FIKON_INTEGRA_MOV_ITSAIDA nao esta na versao do script 74: a SP_FIKON_INTEGRA_MOV_SAIDA nao foi alterada.', 16, 1);
ELSE IF @def IS NULL
     OR HASHBYTES('SHA2_256', @def) <> 0xF8F18E72B1938CB4D1C8DC1832149C0D4034DFFF668E99E3912723EEC2DF37D2
     OR (LEN(@def) - LEN(REPLACE(@def, @de1, N''))) / LEN(@de1) <> 1
     OR (LEN(@def) - LEN(REPLACE(@def, @de2, N''))) / LEN(@de2) <> 1
    RAISERROR('Nada foi alterado na SP_FIKON_INTEGRA_MOV_SAIDA: versao diferente da esperada.', 16, 1);
ELSE
BEGIN
    IF OBJECT_ID('dbo.SP_FIKON_INTEGRA_MOV_SAIDA_BKP74') IS NULL
    BEGIN
        SET @sql = REPLACE(@def, N'[dbo].[SP_FIKON_INTEGRA_MOV_SAIDA]', N'[dbo].[SP_FIKON_INTEGRA_MOV_SAIDA_BKP74]');
        EXEC sys.sp_executesql @sql;
    END
    IF OBJECT_ID('dbo.SP_FIKON_INTEGRA_MOV_SAIDA_BKP74') IS NULL
        RAISERROR('Nao foi possivel guardar a copia SP_FIKON_INTEGRA_MOV_SAIDA_BKP74. Nada foi alterado.', 16, 1);
    ELSE
    BEGIN
        SET @sql = REPLACE(REPLACE(@def, @de1, @para1), @de2, @para2);
        SET @sql = STUFF(@sql, CHARINDEX(N'CREATE', @sql), LEN(N'CREATE'), N'ALTER');
        EXEC sys.sp_executesql @sql;
        PRINT 'SP_FIKON_INTEGRA_MOV_SAIDA alterada (script 74). Copia: SP_FIKON_INTEGRA_MOV_SAIDA_BKP74.';
    END
END
GO

SELECT o.name, CASE WHEN CHARINDEX(N'script 74', OBJECT_DEFINITION(o.object_id)) > 0 THEN 'OK - script 74' ELSE 'ATENCAO - NAO alterada' END AS RESULTADO
  FROM sys.objects o WHERE o.name IN ('SP_FIKON_INTEGRA_MOV_ITSAIDA', 'SP_FIKON_INTEGRA_MOV_SAIDA');
GO
