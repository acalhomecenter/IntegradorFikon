/*
  66 - Cupom FIKON gravado com a data de emissão (não com a data do processamento)  -  14/12/2026
  Base: PRODUÇÃO (SQLPROD), banco dbgemco. Testado antes no DEV (DB-TREINO), com a mesma procedure (mesmo hash).

  Problema: a SP_FIKON_INTEGRA_CUPOM_MOV_SAIDA declarava @dtnota e @dtemissao = getdate(). Venda processada no dia
  da emissão saía certa; venda reprocessada depois (ex.: depois de corrigir um erro) entrava com a data do
  reprocessamento (cupons 113/U06 de 12/12 e 445/U05 de 13/12 entraram como 14/12/2026). O financeiro grava o caixa
  com a DTNOTA da nota, então o caixa também ia para o dia errado.

  O que muda: @dtnota e @dtemissao passam a ser a data do @hrhora (data/hora de emissão que o ApiAcal manda);
  sem @hrhora, continua getdate(). Precisa do ApiAcal novo (ObterDataHoraEmissao em PedidoFikonRepositprio.cs),
  que passa a mandar data + hora da emissão no @hrhora (antes mandava só a hora, que virava "hoje + hora").
  Com o ApiAcal antigo nada muda (o @hrhora chega com a data de hoje).

  Confere a versão (hash), guarda a cópia SP_FIKON_INTEGRA_CUPOM_MOV_SAIDA_BKP66 e só altera se o trecho for achado.
  Como rodar: no SSMS, conectado na PRODUÇÃO, banco dbgemco, executar o script INTEIRO (F5).
  Para voltar atrás: abrir a cópia _BKP66, trocar o nome pelo original e executar como ALTER.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

DECLARE @crlf nchar(2) = NCHAR(13) + NCHAR(10);
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_INTEGRA_CUPOM_MOV_SAIDA'));
DECLARE @de nvarchar(max) = N'declare @dtnota date = getdate()' + @crlf + N'declare @dtemissao date = getdate()';
DECLARE @para nvarchar(max) =
    N'-- script 66: data da emissao (@hrhora), nao a do processamento; sem @hrhora, hoje' + @crlf +
    N'declare @dtnota date = CAST(ISNULL(@hrhora, GETDATE()) AS date)' + @crlf +
    N'declare @dtemissao date = CAST(ISNULL(@hrhora, GETDATE()) AS date)';

IF CHARINDEX(N'script 66', ISNULL(@def, N'')) > 0
BEGIN
    PRINT 'SP_FIKON_INTEGRA_CUPOM_MOV_SAIDA ja esta na versao do script 66. Nada a fazer.';
END
ELSE IF @def IS NULL
     OR HASHBYTES('SHA2_256', @def) <> 0x609AF1584D2146614E478893439FCA252665D2667B177007955ECAC3BE0F3E37
     OR (LEN(@def) - LEN(REPLACE(@def, @de, N''))) / LEN(@de) <> 1
BEGIN
    RAISERROR('Nada foi alterado: SP_FIKON_INTEGRA_CUPOM_MOV_SAIDA esta numa versao diferente da esperada.', 16, 1);
END
ELSE
BEGIN
    DECLARE @sql nvarchar(max);
    IF OBJECT_ID('dbo.SP_FIKON_INTEGRA_CUPOM_MOV_SAIDA_BKP66') IS NULL
    BEGIN
        SET @sql = REPLACE(@def, N'[dbo].[SP_FIKON_INTEGRA_CUPOM_MOV_SAIDA]', N'[dbo].[SP_FIKON_INTEGRA_CUPOM_MOV_SAIDA_BKP66]');
        EXEC sys.sp_executesql @sql;
    END
    IF OBJECT_ID('dbo.SP_FIKON_INTEGRA_CUPOM_MOV_SAIDA_BKP66') IS NULL
    BEGIN
        RAISERROR('Nao foi possivel guardar a copia SP_FIKON_INTEGRA_CUPOM_MOV_SAIDA_BKP66. Nada foi alterado.', 16, 1);
    END
    ELSE
    BEGIN
        SET @sql = REPLACE(@def, @de, @para);
        SET @sql = STUFF(@sql, CHARINDEX(N'CREATE', @sql), LEN(N'CREATE'), N'ALTER');
        EXEC sys.sp_executesql @sql;
        PRINT 'SP_FIKON_INTEGRA_CUPOM_MOV_SAIDA alterada (script 66). Copia: SP_FIKON_INTEGRA_CUPOM_MOV_SAIDA_BKP66.';
    END
END
GO

SELECT CASE WHEN CHARINDEX(N'script 66', OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_INTEGRA_CUPOM_MOV_SAIDA'))) > 0
            THEN 'OK - script 66' ELSE 'ATENCAO - procedure NAO alterada' END AS RESULTADO;
