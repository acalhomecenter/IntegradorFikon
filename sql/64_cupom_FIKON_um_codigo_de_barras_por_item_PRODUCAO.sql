/*
  64 - Cupom FIKON: um código de barras só por item (empate na data duplicava o item)  -  14/12/2026
  Base: PRODUÇÃO (SQLPROD), banco dbgemco. Testado antes no DEV (DB-TREINO), com a mesma procedure (mesmo hash).

  Erro: venda 000000113 (filial 15, série U06, 12/12/2026) voltava com
    'Violation of PRIMARY KEY constraint MOV_ITSAIDA_PK ... (15, 251, 113, U06, Dec 12 2026, 18800, 3)'.
  Causa: na SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA o cursor de inserção do item junta o CAD_CODBARRA da embalagem 0
  pela data de alteração mais recente (TSULTALT = MAX(TSULTALT)). O produto 188005 (ADESIVO 17GR) tem dois códigos
  de barras com a mesma data mais recente (17/04/2012 10:38:15.367): o cursor devolvia 2 linhas e o item era
  inserido duas vezes com o mesmo ITEM. A venda inteira voltava (nada gravado). 26 produtos têm esse empate hoje.

  O que muda: o código de barras passa a ser escolhido com CROSS APPLY TOP (1) (o mais recente; no empate, o maior
  código). Continua exigindo código de barras da embalagem 0, como antes (sem código, o item não é inserido).
  Confere a versão (hash), guarda a cópia SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA_BKP64 e só altera se o trecho for
  achado uma vez.

  Como rodar: no SSMS, conectado na PRODUÇÃO, banco dbgemco, executar o script INTEIRO (F5).
  Depois: reprocessar na FIKON a venda 000000113 (fila de integração do PDV).
  Para voltar atrás: abrir a cópia _BKP64, trocar o nome pelo original e executar como ALTER.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

DECLARE @crlf nchar(2) = NCHAR(13) + NCHAR(10);
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA'));
DECLARE @de nvarchar(max) =
    N'inner join CAD_CODBARRA bar on' + @crlf +
    N'bar.CODPROD=pro.CODPROD' + @crlf +
    N'and bar.CODEMBAL=0' + @crlf +
    N'and bar.TSULTALT = (select MAX(TSULTALT) from dbgemco..CAD_CODBARRA where CODPROD=pro.CODPROD and CODEMBAL=0)';
DECLARE @para nvarchar(max) =
    N'-- script 64: um codigo de barras so (com empate na data o cursor devolvia 2 linhas e duplicava o item)' + @crlf +
    N'cross apply (select top (1) b64.CODBARRA from dbgemco..CAD_CODBARRA b64' + @crlf +
    N'             where b64.CODPROD=pro.CODPROD and b64.CODEMBAL=0' + @crlf +
    N'             order by b64.TSULTALT desc, b64.CODBARRA desc) bar';

IF CHARINDEX(N'script 64', ISNULL(@def, N'')) > 0
BEGIN
    PRINT 'SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA ja esta na versao do script 64. Nada a fazer.';
END
ELSE IF @def IS NULL
     OR HASHBYTES('SHA2_256', @def) <> 0x84413C012C9EF620587A0D37C50B12BADDF8FD1C3C54B60C75EE803317DA101B
     OR (LEN(@def) - LEN(REPLACE(@def, @de, N''))) / LEN(@de) <> 1
BEGIN
    RAISERROR('Nada foi alterado: SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA esta numa versao diferente da esperada.', 16, 1);
END
ELSE
BEGIN
    DECLARE @sql nvarchar(max);
    IF OBJECT_ID('dbo.SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA_BKP64') IS NULL
    BEGIN
        SET @sql = REPLACE(@def, N'[dbo].[SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA]', N'[dbo].[SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA_BKP64]');
        EXEC sys.sp_executesql @sql;
    END
    IF OBJECT_ID('dbo.SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA_BKP64') IS NULL
    BEGIN
        RAISERROR('Nao foi possivel guardar a copia SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA_BKP64. Nada foi alterado.', 16, 1);
    END
    ELSE
    BEGIN
        SET @sql = REPLACE(@def, @de, @para);
        SET @sql = STUFF(@sql, CHARINDEX(N'CREATE PROC', @sql), LEN(N'CREATE PROC'), N'ALTER PROC');
        EXEC sys.sp_executesql @sql;
        PRINT 'SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA alterada (script 64). Copia: SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA_BKP64.';
    END
END
GO

/* Conferência: versão nova e quantas linhas o cursor passa a devolver para o produto do erro (esperado: 1). */
SELECT CASE WHEN CHARINDEX(N'script 64', OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA'))) > 0
            THEN 'OK - script 64' ELSE 'ATENCAO - procedure NAO alterada' END AS RESULTADO;

SELECT COUNT(*) AS LINHAS_DO_CURSOR_PRODUTO_188005
FROM CAD_ITPROD itp
INNER JOIN CAD_PROD pro ON itp.CODPROD = pro.CODPROD
CROSS APPLY (SELECT TOP (1) b64.CODBARRA FROM dbgemco..CAD_CODBARRA b64
             WHERE b64.CODPROD = pro.CODPROD AND b64.CODEMBAL = 0
             ORDER BY b64.TSULTALT DESC, b64.CODBARRA DESC) bar
INNER JOIN CAD_PRECO pco ON pco.CODFIL = 8 AND pco.CODITPROD = itp.CODITPROD AND pco.CODEMBAL = 0
INNER JOIN VEN_PRODFIL cus ON cus.CODFIL = 8 AND cus.CODPROD = pro.CODPROD
INNER JOIN CAD_EMBAL emb ON emb.CODPROD = pro.CODPROD AND emb.CODEMBAL = 0
WHERE itp.CODITPROD = 18800;
