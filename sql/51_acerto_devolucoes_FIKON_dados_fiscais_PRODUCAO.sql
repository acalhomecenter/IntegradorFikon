/* =====================================================================================================
   Script 51 (27/11/2026) - Acerta os dados fiscais das devoluções da FIKON já gravadas
   Depende do script 50 (SP_FIKON_DEVOLUCAO_DADOS_FISCAIS e de-para).

   Passa por todas as devoluções integradas pela FIKON (ENT_NOTA tipo 26, IDENTPROC '...INTEGRADOR FIKON',
   com chave de NF-e, não canceladas), de qualquer filial, e chama SP_FIKON_DEVOLUCAO_DADOS_FISCAIS em cada uma.
   Hoje: filial 15 notas 1, 2 e 11 (série 2) e filial 502 notas 20 e 27 (série 1).
   Se alguma der erro (CFOP/CST sem de-para), nada é gravado e a mensagem diz qual item falta.

   @APLICAR = 0 mostra o antes e o depois e desfaz (ROLLBACK). Rode com 0, confira, depois com 1.
   ===================================================================================================== */

USE [dbgemco]
GO

SET XACT_ABORT ON;
SET NOCOUNT ON;

DECLARE @APLICAR bit = 0;

DECLARE @notas TABLE (CODFIL int, TPNOTA numeric(3,0), CODREMET numeric(15,0), SERIE varchar(3), NUMNOTA numeric(9,0), DTNOTA date);
INSERT INTO @notas
SELECT n.CODFIL, n.TPNOTA, n.CODREMET, n.SERIE, n.NUMNOTA, CAST(n.DTNOTA AS date)
  FROM dbo.ENT_NOTA n
 WHERE n.TPNOTA = 26 AND n.IDENTPROC LIKE '%INTEGRADOR FIKON%' AND n.CHAVENFE IS NOT NULL AND n.STATUS <> 9;

SELECT 'ANTES' momento, n.CODFIL, n.SERIE, n.NUMNOTA, n.VLTOTAL, n.VLMERCAD, n.VLOUTRAS, n.CODCONTR, n.STATUSNFE,
       e.ITEM, e.CODITPROD, CONVERT(varchar(3), e.CODNATOP) + CONVERT(varchar(1), e.CODNATOPCOMPL) cfop, e.CTF, e.ALIQICM,
       e.VLOUTRAS it_outras, e.CSTPIS, e.VLPIS, e.VLCOFINS, e.CEST, e.VLCBS
  FROM @notas t
  JOIN dbo.ENT_NOTA n ON n.CODFIL = t.CODFIL AND n.TPNOTA = t.TPNOTA AND n.CODREMET = t.CODREMET AND n.SERIE = t.SERIE AND n.NUMNOTA = t.NUMNOTA AND n.DTNOTA = t.DTNOTA
  JOIN dbo.ENT_ITENT e ON e.CODFIL = n.CODFIL AND e.TPNOTA = n.TPNOTA AND e.CODREMET = n.CODREMET AND e.SERIE = n.SERIE AND e.NUMNOTA = n.NUMNOTA AND e.DTNOTA = n.DTNOTA
 ORDER BY n.CODFIL, n.NUMNOTA, e.ITEM;

BEGIN TRAN;

DECLARE @codfil int, @tpnota numeric(3,0), @codremet numeric(15,0), @serie varchar(3), @numnota numeric(9,0), @dtnota date;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT CODFIL, TPNOTA, CODREMET, SERIE, NUMNOTA, DTNOTA FROM @notas;
OPEN c;
FETCH NEXT FROM c INTO @codfil, @tpnota, @codremet, @serie, @numnota, @dtnota;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC dbo.SP_FIKON_DEVOLUCAO_DADOS_FISCAIS @codfil, @tpnota, @codremet, @serie, @numnota, @dtnota;
    FETCH NEXT FROM c INTO @codfil, @tpnota, @codremet, @serie, @numnota, @dtnota;
END
CLOSE c;
DEALLOCATE c;

SELECT 'DEPOIS' momento, n.CODFIL, n.SERIE, n.NUMNOTA, n.VLTOTAL, n.VLMERCAD, n.VLOUTRAS, n.CODCONTR, n.STATUSNFE,
       e.ITEM, e.CODITPROD, CONVERT(varchar(3), e.CODNATOP) + CONVERT(varchar(1), e.CODNATOPCOMPL) cfop, e.CTF, e.ALIQICM,
       e.VLOUTRAS it_outras, e.CSTPIS, e.VLPIS, e.VLCOFINS, e.CEST, e.VLCBS
  FROM @notas t
  JOIN dbo.ENT_NOTA n ON n.CODFIL = t.CODFIL AND n.TPNOTA = t.TPNOTA AND n.CODREMET = t.CODREMET AND n.SERIE = t.SERIE AND n.NUMNOTA = t.NUMNOTA AND n.DTNOTA = t.DTNOTA
  JOIN dbo.ENT_ITENT e ON e.CODFIL = n.CODFIL AND e.TPNOTA = n.TPNOTA AND e.CODREMET = n.CODREMET AND e.SERIE = n.SERIE AND e.NUMNOTA = n.NUMNOTA AND e.DTNOTA = n.DTNOTA
 ORDER BY n.CODFIL, n.NUMNOTA, e.ITEM;

IF @APLICAR = 1
BEGIN
    COMMIT;
    PRINT 'Devoluções acertadas (COMMIT).';
END
ELSE
BEGIN
    ROLLBACK;
    PRINT 'Simulação: nada gravado (ROLLBACK). Troque @APLICAR para 1 para gravar.';
END
GO
