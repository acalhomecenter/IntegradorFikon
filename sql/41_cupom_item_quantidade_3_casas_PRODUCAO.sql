/* =====================================================================================================
   Script 41 (26/11/2026) - Cupom FIKON com quantidade fracionada (3 casas)

   Erro: DEVOLUCAO "ChCriacao não localizada". A consulta da venda na FIKON falhava ao ler o retorno:
   "Input string 0.493 is not a valid integer. Path dadosVenda.produtos[0].quantidadeTotal" (venda 2045589).
   A ApiAcal lia as quantidades como inteiro; foi corrigida para decimal.

   Aqui: o parâmetro @qtcomp da SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA era numeric(15,2) e arredondava 0,493 para 0,49.
   Passa a numeric(15,3), igual à MOV_ITSAIDA.QTCOMP (numeric(9,3)). O resto da proc não muda.

   O texto atual é conferido pelo hash (versão em produção em 26/11/2026); se estiver diferente, nada é alterado.
   Guarda uma cópia: SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA_BKP41. Pode rodar de novo sem efeito.
   ===================================================================================================== */

USE [dbgemco]
GO

DECLARE @d nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA'));
DECLARE @antes nvarchar(100) = N' @qtcomp numeric(15,2),';
DECLARE @depois nvarchar(100) = N' @qtcomp numeric(15,3),   -- script 41: 3 casas (item fracionado), antes (15,2)';
DECLARE @b nvarchar(max);

IF CHARINDEX(N'-- script 41', @d) > 0
BEGIN
    PRINT 'SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA ja esta com o script 41. Nada a fazer.';
END
ELSE IF HASHBYTES('SHA2_256', @d) <> 0xC160333690DDB23C1B1B2F6C95D759ABA0C52A07BCAE295F0C67567AFCE5B7B2
BEGIN
    RAISERROR('SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA diferente da versao esperada. Nada alterado.', 16, 1);
END
ELSE IF (LEN(@d) - LEN(REPLACE(@d, @antes, N''))) / LEN(@antes) <> 1
BEGIN
    RAISERROR('Trecho "@qtcomp numeric(15,2)," nao encontrado uma unica vez. Nada alterado.', 16, 1);
END
ELSE
BEGIN
    IF OBJECT_ID('dbo.SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA_BKP41') IS NULL
    BEGIN
        SET @b = REPLACE(@d, N'[dbo].[SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA]', N'[dbo].[SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA_BKP41]');
        EXEC sys.sp_executesql @b;
    END

    SET @d = REPLACE(@d, @antes, @depois);
    SET @d = STUFF(@d, CHARINDEX(N'CREATE', @d), 6, N'ALTER');
    EXEC sys.sp_executesql @d;

    PRINT 'SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA alterada (@qtcomp numeric(15,3)). Copia: SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA_BKP41.';
END
GO

-- confere: @qtcomp com precisão 15 e escala 3
SELECT p.name, TYPE_NAME(p.user_type_id) AS tipo, p.precision, p.scale
  FROM sys.parameters p
 WHERE p.object_id = OBJECT_ID('dbo.SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA') AND p.name = '@qtcomp';
GO
