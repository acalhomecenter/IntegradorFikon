/* =====================================================================================================
   Script 47 (27/11/2026) - SP_RATEIO_ESTOQUE_MENSAL: todas as filiais com estoque (relatório Fluig
   "CONSULTA RATEIO ESTOQUE MENSAL")

   Problema: a proc tinha um bloco fixo por filial (1, 3, 5, 7, 8, 9, 11, 13, 15, 17, 19, 21, 27, 150, 300,
   501, 502, 503, 900) unidos por UNION. Filial nova ou fora da lista não aparece. A 25 (Franquia Limoeiro)
   tem estoque em 31/10/2026 (2.010 un., R$ 56.717,16) e ficava de fora.

   Correção: uma consulta só, agrupada por filial, com os mesmos filtros e as mesmas colunas
   (CODFIL, dtestoque, mes, FISICO, CMUP). Continua fora a filial 500 (AVARIA), que também não estava na
   lista antiga. Conferido em produção para 31/10/2026: valores iguais aos do relatório para todas as
   filiais que já apareciam, mais a filial 25.

   Guarda a versão atual em SP_RATEIO_ESTOQUE_MENSAL_BKP47 antes de alterar. Pode rodar de novo.
   ===================================================================================================== */

USE [dbgemco]
GO

IF OBJECT_ID('dbo.SP_RATEIO_ESTOQUE_MENSAL_BKP47') IS NULL
BEGIN
    DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID('dbo.SP_RATEIO_ESTOQUE_MENSAL'));
    SET @def = REPLACE(@def, 'CREATE PROC [dbo].[SP_RATEIO_ESTOQUE_MENSAL]', 'CREATE PROC [dbo].[SP_RATEIO_ESTOQUE_MENSAL_BKP47]');
    IF CHARINDEX('SP_RATEIO_ESTOQUE_MENSAL_BKP47', @def) = 0
        THROW 50147, 'Backup não gerado: cabeçalho da proc diferente do esperado. Nada foi alterado.', 1;
    EXEC (@def);
END
GO

ALTER PROC [dbo].[SP_RATEIO_ESTOQUE_MENSAL]
    @dataini date,
    @datafim date
AS
-- RATEIO ESTOQUE MENSAL (relatório Fluig). Script 47 (27/11/2026): todas as filiais com estoque no período,
-- numa consulta só (antes, um bloco fixo por filial; a 25 ficava de fora). A filial 500 (AVARIA) continua fora.
-- Versão anterior: SP_RATEIO_ESTOQUE_MENSAL_BKP47.
--exec SP_RATEIO_ESTOQUE_MENSAL '2026-10-31', '2026-10-31'
SET NOCOUNT ON;

SELECT RES.CODFIL, RES.dtestoque, SUBSTRING(RES.dtestoque, 4, 2) AS mes, RES.FISICO, RES.CMUP
FROM (
    SELECT inv_estoque.codfil,
           CONVERT(varchar(10), inv_estoque.dtestoque, 103) AS dtestoque,
           SUM(inv_estoque.fisico) FISICO,
           CONVERT(NUMERIC(17, 2), SUM(ROUND(inv_estoque.cmup * inv_estoque.fisico, 2))) 'CMUP'
      FROM inv_estoque
      JOIN cad_itprod ON cad_itprod.coditprod = inv_estoque.CODITPROD
     WHERE inv_estoque.dtestoque BETWEEN @dataini AND @datafim
       AND inv_estoque.fisico > 0
       AND cad_itprod.CODLINHA NOT IN (16, 39)
       AND inv_estoque.codfil <> 500   -- AVARIA
     GROUP BY inv_estoque.dtestoque, inv_estoque.codfil
) RES
ORDER BY 3, 1;
GO

-- Conferência:
-- EXEC dbo.SP_RATEIO_ESTOQUE_MENSAL '2026-10-31', '2026-10-31';
