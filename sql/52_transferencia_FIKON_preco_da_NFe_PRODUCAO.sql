/* =====================================================================================================
   Script 52 (27/11/2026) - Transferência FIKON: preço e total do item = os da NF-e emitida pela FIKON

   Antes: SP_FIKON_INTEGRA_TRANSFERENCIA_MOV_ITSAIDA trocava o preço da FIKON pelo custo (CMUP) da
   VEN_PRODFIL da filial 8 (fixa na proc) e recalculava o total. O valor da nota no Gemco ficava diferente
   da NF-e (ex.: NF-e 29 da 502: R$ 321,48 na NF-e, R$ 321,60 no Gemco).

   Agora:
     - PRECOUNIT / VLTOTITEM / VLTOTAL do item = preço e total que a ApiAcal manda da FIKON
       (@precounit / @vltotal); sem preço, preço = total / quantidade. ICMS, CBS/IBS e os totais da nota e do
       pedido continuam calculados sobre esse total, pelo mesmo código de antes.
     - Os campos de CUSTO (CMUP, CMUPI, CUE) continuam vindo da VEN_PRODFIL, agora da filial de custo da
       filial de origem (CAD_FILIAL.CODFILCUST; hoje 8 para todas), sem número fixo. Produto sem custo não
       bloqueia mais a transferência (custo fica 0), porque o preço não depende mais dele.

   Como: lê a definição atual da proc em produção, troca só o bloco do preço (localizado por marcadores) e os
   comentários dos parâmetros, e faz ALTER. O resto da proc fica igual. Se algum marcador não for encontrado,
   para sem alterar nada. Guarda a versão atual em SP_FIKON_INTEGRA_TRANSFERENCIA_MOV_ITSAIDA_BKP52.
   A ApiAcal não muda (já manda preço e total da FIKON).

   O acerto da NF-e 29 da 502, já gravada com o custo, está no script 53.
   ===================================================================================================== */

USE [dbgemco]
GO

SET XACT_ABORT ON;
SET NOCOUNT ON;

DECLARE @proc sysname = N'dbo.SP_FIKON_INTEGRA_TRANSFERENCIA_MOV_ITSAIDA';
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(@proc));
DECLARE @bkp nvarchar(max), @novo nvarchar(max), @bloco nvarchar(max), @params nvarchar(max);
DECLARE @ini int, @fim int, @marcaFim nvarchar(200);

IF @def IS NULL
    THROW 50152, 'Proc SP_FIKON_INTEGRA_TRANSFERENCIA_MOV_ITSAIDA não encontrada.', 1;

IF CHARINDEX(N'script 52', @def) > 0
    THROW 50152, 'A proc já está com a alteração do script 52. Nada a fazer.', 1;

/* ---- 1. Backup ---- */
IF OBJECT_ID(N'dbo.SP_FIKON_INTEGRA_TRANSFERENCIA_MOV_ITSAIDA_BKP52') IS NULL
BEGIN
    SET @bkp = STUFF(@def, CHARINDEX(N'SP_FIKON_INTEGRA_TRANSFERENCIA_MOV_ITSAIDA', @def),
                     LEN(N'SP_FIKON_INTEGRA_TRANSFERENCIA_MOV_ITSAIDA'), N'SP_FIKON_INTEGRA_TRANSFERENCIA_MOV_ITSAIDA_BKP52');
    EXEC (@bkp);
END

SET @novo = @def;

/* ---- 2. Comentários dos parâmetros @precounit e @vltotal ---- */
SET @ini = CHARINDEX(N'@precounit  numeric(17,4),', @novo);
SET @fim = CHARINDEX(N'@lotes', @novo, @ini);
IF @ini = 0 OR @fim = 0
    THROW 50152, 'Marcador dos parâmetros (@precounit / @lotes) não encontrado. Nada foi alterado.', 1;

SET @params = N'@precounit  numeric(17,4),          -- preço unitário da NF-e da FIKON (sem preço: total / quantidade)' + NCHAR(10)
            + N'    @vltotal    numeric(15,2),          -- total do item na NF-e da FIKON' + NCHAR(10)
            + N'    ';
SET @novo = STUFF(@novo, @ini, @fim - @ini, @params);

/* ---- 3. Bloco do preço: do comentário do custo até o cálculo de @U ---- */
SET @marcaFim = N'SET @U         = CAST(@vltotal AS numeric(28,15)) / @qtcomp';
SET @ini = CHARINDEX(N'-- Custo: VEN_PRODFIL da filial 8', @novo);
SET @fim = CHARINDEX(@marcaFim, @novo, @ini);
IF @ini = 0 OR @fim = 0
    THROW 50152, 'Marcador do bloco do preço (custo da filial 8 / cálculo de @U) não encontrado. Nada foi alterado.', 1;
SET @fim = @fim + LEN(@marcaFim);

SET @bloco =
      N'-- Script 52 (27/11/2026): custo (CMUP/CMUPI/CUE) da VEN_PRODFIL da filial de custo da origem' + NCHAR(10)
    + N'-- (CAD_FILIAL.CODFILCUST; sem ela, a própria origem). Só preenche os campos de custo do item.' + NCHAR(10)
    + N'SELECT @codfilcust = ISNULL(NULLIF(f.CODFILCUST, 0), @codfil) FROM dbo.CAD_FILIAL f WHERE f.CODFIL = @codfil' + NCHAR(10)
    + NCHAR(10)
    + N'SELECT @cmup = cus.CMUP, @cmupi = cus.CMUPI, @cue = cus.CUE' + NCHAR(10)
    + N'  FROM dbo.VEN_PRODFIL cus' + NCHAR(10)
    + N' WHERE cus.CODFIL = @codfilcust AND cus.CODPROD = @codprod' + NCHAR(10)
    + NCHAR(10)
    + N'SET @cmup  = ISNULL(@cmup, 0)' + NCHAR(10)
    + N'SET @cmupi = ISNULL(@cmupi, 0)' + NCHAR(10)
    + N'SET @cue   = ISNULL(@cue, 0)' + NCHAR(10)
    + NCHAR(10)
    + N'-- Script 52: PREÇO DA TRANSFERÊNCIA = preço e total da NF-e emitida pela FIKON (como vieram da ApiAcal).' + NCHAR(10)
    + N'-- ICMS, CBS/IBS e os totais da nota e do pedido são calculados sobre este total, como antes.' + NCHAR(10)
    + N'SET @vltotal = ROUND(@vltotal, 2)' + NCHAR(10)
    + N'IF ISNULL(@precounit, 0) <= 0' + NCHAR(10)
    + N'    SET @precounit = ROUND(@vltotal / @qtcomp, 4)' + NCHAR(10)
    + N'SET @U         = CAST(@vltotal AS numeric(28,15)) / @qtcomp';

SET @novo = STUFF(@novo, @ini, @fim - @ini, @bloco);

/* ---- 4. Registro da alteração no cabeçalho e CREATE -> ALTER ---- */
SET @ini = CHARINDEX(N'(script 10_transferencia_FIKON.sql).', @novo);
IF @ini = 0
    THROW 50152, 'Marcador do cabeçalho (script 10) não encontrado. Nada foi alterado.', 1;
SET @ini = CHARINDEX(NCHAR(10), @novo, @ini);   /* fim da linha do comentário "Criada em ..." */
IF @ini = 0
    THROW 50152, 'Fim da linha do cabeçalho não encontrado. Nada foi alterado.', 1;
SET @novo = STUFF(@novo, @ini, 0, NCHAR(10) + N'-- Alterada pelo script 52 (27/11/2026): preço e total do item = os da NF-e da FIKON; custo pela'
                                + NCHAR(10) + N'-- filial de custo da origem (CAD_FILIAL.CODFILCUST). Versão anterior: ..._BKP52.');

SET @ini = CHARINDEX(N'CREATE PROC', @novo);
IF @ini = 0 OR @ini > 50
    THROW 50152, 'Início "CREATE PROC" não encontrado. Nada foi alterado.', 1;
SET @novo = STUFF(@novo, @ini, LEN(N'CREATE PROC'), N'ALTER PROC');

EXEC (@novo);
PRINT 'SP_FIKON_INTEGRA_TRANSFERENCIA_MOV_ITSAIDA alterada (script 52). Backup: SP_FIKON_INTEGRA_TRANSFERENCIA_MOV_ITSAIDA_BKP52.';
GO

-- Conferência: o bloco novo e que a filial 8 fixa saiu
SELECT CASE WHEN OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_INTEGRA_TRANSFERENCIA_MOV_ITSAIDA')) LIKE '%script 52%' THEN 'OK' ELSE 'FALHOU' END AS alterada,
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_INTEGRA_TRANSFERENCIA_MOV_ITSAIDA')) LIKE '%@codfilcust = 8%' THEN 'AINDA FIXA' ELSE 'OK' END AS filial_8_fixa,
       OBJECT_ID('dbo.SP_FIKON_INTEGRA_TRANSFERENCIA_MOV_ITSAIDA_BKP52') AS id_backup;
GO
