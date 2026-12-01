/* =====================================================================================================
   Script 42 (26/11/2026) - Devolução FIKON gravada com a data de emissão da nota

   A SP_FIKON_INTEGRA_DEVOLUCAO gravava a ENT_NOTA (DTEMISSAO, DTNOTA) e a ENT_NOTASAI com a data do dia
   (getdate()). Devolução emitida num dia e integrada em outro (ex.: DEVOLUCAO 11, emitida em 25/11 e reprocessada
   em 26/11 por causa da quantidade fracionada) entrava com a data errada. Corrigir depois não é seguro: a DTNOTA
   faz parte da chave da ENT_NOTA, ENT_ITENT, ENT_NOTASAI e ENT_ITNOTASAI.

   Agora a proc recebe @dtnota (opcional) = data de emissão da nota de devolução na FIKON, que a ApiAcal manda.
   Sem @dtnota, continua com a data do dia (ApiAcal antiga continua funcionando).
   Os itens (SP_FIKON_INTEGRA_ITEM_DEVOLUCAO) já pegam a data do cabeçalho da ENT_NOTA; não mudam.

   Duas linhas mudam; o texto atual é conferido pelo hash (versão em produção em 26/11/2026).
   Guarda uma cópia: SP_FIKON_INTEGRA_DEVOLUCAO_BKP42. Pode rodar de novo sem efeito.
   ===================================================================================================== */

USE [dbgemco]
GO

DECLARE @d nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_INTEGRA_DEVOLUCAO'));
DECLARE @crlf nchar(2) = NCHAR(13) + NCHAR(10);
DECLARE @antes1 nvarchar(200) = N'@numnota numeric(12)' + @crlf + @crlf + N'as';
DECLARE @depois1 nvarchar(300) = N'@numnota numeric(12),' + @crlf
      + N'@dtnota date = NULL   -- script 42: data de emissão da devolução na FIKON (sem ela, a data do dia)' + @crlf + @crlf + N'as';
DECLARE @antes2 nvarchar(200) = N'declare @data date = getdate()';
DECLARE @depois2 nvarchar(300) = N'declare @data date = ISNULL(@dtnota, CAST(getdate() AS date))   -- script 42';
DECLARE @b nvarchar(max);

IF CHARINDEX(N'-- script 42', @d) > 0
BEGIN
    PRINT 'SP_FIKON_INTEGRA_DEVOLUCAO ja esta com o script 42. Nada a fazer.';
END
ELSE IF HASHBYTES('SHA2_256', @d) <> 0xA0020FB813407BA193530460273BA837A186630C4249895C2BD022F1EDF41873
BEGIN
    RAISERROR('SP_FIKON_INTEGRA_DEVOLUCAO diferente da versao esperada. Nada alterado.', 16, 1);
END
ELSE IF (LEN(@d) - LEN(REPLACE(@d, @antes1, N''))) / LEN(@antes1) <> 1
     OR (LEN(@d) - LEN(REPLACE(@d, @antes2, N''))) / LEN(@antes2) <> 1
BEGIN
    RAISERROR('Trechos esperados nao encontrados uma unica vez. Nada alterado.', 16, 1);
END
ELSE
BEGIN
    IF OBJECT_ID('dbo.SP_FIKON_INTEGRA_DEVOLUCAO_BKP42') IS NULL
    BEGIN
        SET @b = REPLACE(@d, N'[dbo].[SP_FIKON_INTEGRA_DEVOLUCAO]', N'[dbo].[SP_FIKON_INTEGRA_DEVOLUCAO_BKP42]');
        EXEC sys.sp_executesql @b;
    END

    SET @d = REPLACE(@d, @antes1, @depois1);
    SET @d = REPLACE(@d, @antes2, @depois2);
    SET @d = STUFF(@d, CHARINDEX(N'CREATE', @d), 6, N'ALTER');
    EXEC sys.sp_executesql @d;

    PRINT 'SP_FIKON_INTEGRA_DEVOLUCAO alterada (@dtnota). Copia: SP_FIKON_INTEGRA_DEVOLUCAO_BKP42.';
END
GO

-- confere: deve aparecer o parâmetro @dtnota (date)
SELECT p.name, TYPE_NAME(p.user_type_id) AS tipo, p.has_default_value
  FROM sys.parameters p
 WHERE p.object_id = OBJECT_ID('dbo.SP_FIKON_INTEGRA_DEVOLUCAO')
 ORDER BY p.parameter_id;
GO
