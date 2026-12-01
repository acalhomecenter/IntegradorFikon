/* =====================================================================================================
   Script 53 (27/11/2026) - Acerta o preço de uma transferência FIKON já gravada com o custo (antes do script 52)

   Caso: NF-e 29 série 1 da filial 502 para a filial 5 (ChCriação FIKON 1938208), chave
   23261107201916001716550010000000291095711103. Gravada com 12 x 26,80 = 321,60 (custo da filial 8);
   na NF-e da FIKON é 12 x 26,79 = 321,48.

   O que faz, com os preços da NF-e informados abaixo (@itens), recalculando como a
   SP_FIKON_INTEGRA_TRANSFERENCIA_MOV_ITSAIDA (script 52):
     - MOV_ITSAIDA: PRECOUNIT, PRECOORIG, VLTOTITEM, VLTOTAL e os valores de ICMS (base, valor, isento, não
       tributado, outras, colunas ...F por unidade, VLICMOPERSTF) e de CBS/IBS, pelo CTF e alíquotas já gravados;
     - MOV_ITPED: PRECOUNIT, PRECOORIG, VLTOTITEM;
     - MOV_SAIDA e MOV_PEDIDO: totais refeitos a partir dos itens (mesmas fórmulas da proc).
   Campos de custo (CMUP, CUE...), estoque, lote, status e NF-e não mudam. As triggers de UPDATE que mexem em
   fila (EAI, réplica de NF-e) só disparam com mudança de STATUS/STATUSNFE, que o script não altera.

   Para por segurança se: a nota não é transferência FIKON (tipo 144, IDENTPROC "INTEGRADOR FIKON - TRANSFERENCIA"),
   está cancelada, algum item informado não existe na nota (ou falta item), já existe ENTRADA da nota na filial de
   destino ou a nota já está escriturada (FIS_REGSAIDAS). Nesses casos o acerto precisa ser outro.

   @APLICAR = 0 mostra antes/depois e desfaz (ROLLBACK). Rode com 0, confira, depois com 1.
   ===================================================================================================== */

USE [dbgemco]
GO

SET XACT_ABORT ON;
SET NOCOUNT ON;

DECLARE @APLICAR bit = 0;

/* ---- Nota e preços da NF-e da FIKON (um item por linha) ---- */
DECLARE @chave varchar(44) = '23261107201916001716550010000000291095711103';
DECLARE @itens TABLE (CODITPROD numeric(10,0) PRIMARY KEY, PRECOUNIT numeric(17,4) NOT NULL, VLTOTAL numeric(15,2) NOT NULL);
INSERT INTO @itens (CODITPROD, PRECOUNIT, VLTOTAL) VALUES
    (12208, 26.79, 321.48);   /* LUSA RAZ 409 900ML PETROLUSA - código FIKON 122085 */

DECLARE @codfil numeric(5,0), @tpnota numeric(3,0), @numnota numeric(9,0), @serie varchar(3), @dtnota datetime,
        @numpedven numeric(12,0), @status numeric(2,0), @ident varchar(250), @msg varchar(400);

SELECT @codfil = CODFIL, @tpnota = TPNOTA, @numnota = NUMNOTA, @serie = SERIE, @dtnota = DTNOTA,
       @numpedven = NUMPEDVEN, @status = STATUS, @ident = IDENTPROC
  FROM dbo.MOV_SAIDA WHERE CHAVENFE = @chave;

IF @codfil IS NULL
    THROW 50153, 'Nota não encontrada na MOV_SAIDA pela chave.', 1;
IF @tpnota <> 144 OR ISNULL(@ident, '') NOT LIKE 'INTEGRADOR FIKON - TRANSFERENCIA%'
    THROW 50153, 'A nota não é uma transferência integrada pela FIKON (tipo 144 / IDENTPROC). Nada foi alterado.', 1;
IF @status = 9
    THROW 50153, 'Nota cancelada. Nada foi alterado.', 1;
IF EXISTS (SELECT 1 FROM dbo.ENT_NOTA WHERE CHAVENFE = @chave)
    THROW 50153, 'Já existe entrada desta nota na filial de destino: o acerto precisa incluir a entrada. Nada foi alterado.', 1;
IF EXISTS (SELECT 1 FROM dbo.FIS_REGSAIDAS WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND NUMNOTA = @numnota AND SERIE = @serie
                                              AND DTNOTA = @dtnota AND DTEXCLUSAO IS NULL)
    THROW 50153, 'A nota já está escriturada (FIS_REGSAIDAS): acerte e reprocesse a escrituração. Nada foi alterado.', 1;
IF EXISTS (SELECT 1 FROM @itens t WHERE NOT EXISTS (
               SELECT 1 FROM dbo.MOV_ITSAIDA i WHERE i.CODFIL = @codfil AND i.TPNOTA = @tpnota AND i.NUMNOTA = @numnota
                                                 AND i.SERIE = @serie AND i.DTNOTA = @dtnota AND i.CODITPROD = t.CODITPROD))
   OR EXISTS (SELECT 1 FROM dbo.MOV_ITSAIDA i WHERE i.CODFIL = @codfil AND i.TPNOTA = @tpnota AND i.NUMNOTA = @numnota
                                                 AND i.SERIE = @serie AND i.DTNOTA = @dtnota
                                                 AND NOT EXISTS (SELECT 1 FROM @itens t WHERE t.CODITPROD = i.CODITPROD))
    THROW 50153, 'Os itens informados em @itens não batem com os itens da nota. Nada foi alterado.', 1;
IF EXISTS (SELECT 1 FROM @itens WHERE PRECOUNIT <= 0 OR VLTOTAL <= 0)
    THROW 50153, 'Preço ou total zerado em @itens. Nada foi alterado.', 1;

SELECT 'ANTES' momento, i.ITEM, i.CODITPROD, i.QTCOMP, i.PRECOUNIT, i.VLTOTITEM, i.VLTOTAL, i.CTF, i.VLBASEICMS, i.VLICM,
       i.VLOUTRAS, i.VLOUTRASF, i.VLICMOPERSTF, i.VLBASECBS, i.VLCBS, s.VLTOTAL nota_total, p.VLTOTAL pedido_total
  FROM dbo.MOV_ITSAIDA i
  JOIN dbo.MOV_SAIDA s ON s.CODFIL = i.CODFIL AND s.TPNOTA = i.TPNOTA AND s.NUMNOTA = i.NUMNOTA AND s.SERIE = i.SERIE AND s.DTNOTA = i.DTNOTA
  LEFT JOIN dbo.MOV_PEDIDO p ON p.CODFIL = s.CODFIL AND p.TIPOPED = 2 AND p.NUMPEDVEN = s.NUMPEDVEN
 WHERE s.CHAVENFE = @chave ORDER BY i.ITEM;

BEGIN TRAN;

/* ---- Itens da nota: mesmas fórmulas da proc, sobre o total da NF-e ---- */
UPDATE i SET
    PRECOUNIT     = t.PRECOUNIT,
    PRECOORIG     = t.PRECOUNIT,
    VLTOTITEM     = t.VLTOTAL,
    VLTOTAL       = t.VLTOTAL,
    VLBASEICMS    = c.vlbaseicm,
    VLICM         = c.vlicm,
    VLNTRIBUT     = c.vlntribut,
    VLISENTO      = c.vlisento,
    VLOUTRAS      = c.vloutras,
    VLBASEICMSF   = c.vlbaseicmsf,
    VLICMF        = c.vlicmf,
    VLNTRIBUTF    = c.vlntributf,
    VLISENTOF     = c.vlisentof,
    VLOUTRASF     = c.vloutrasf,
    VLICMOPERSTF  = c.vlicmoperstf,
    VLBASECBS     = CASE WHEN ISNULL(i.ALIQCBS, 0) > 0 OR ISNULL(i.ALIQIBS, 0) > 0 THEN ROUND(u.U, 9, 1) ELSE 0 END,
    VLBASEIBS     = CASE WHEN ISNULL(i.ALIQCBS, 0) > 0 OR ISNULL(i.ALIQIBS, 0) > 0 THEN ROUND(u.U, 9, 1) ELSE 0 END,
    VLCBS         = CASE WHEN ISNULL(i.ALIQCBS, 0) > 0 OR ISNULL(i.ALIQIBS, 0) > 0 THEN ROUND(u.U * ISNULL(i.ALIQCBS, 0) / 100, 9, 1) ELSE 0 END,
    VLIBS         = CASE WHEN ISNULL(i.ALIQCBS, 0) > 0 OR ISNULL(i.ALIQIBS, 0) > 0 THEN ROUND(u.U * ISNULL(i.ALIQIBS, 0) / 100, 9, 1) ELSE 0 END,
    VLBASEIBSMUN  = CASE WHEN (ISNULL(i.ALIQCBS, 0) > 0 OR ISNULL(i.ALIQIBS, 0) > 0) AND ISNULL(i.ALIQIBSMUN, 0) > 0 THEN ROUND(u.U, 9, 1) ELSE 0 END,
    VLIBSMUN      = CASE WHEN (ISNULL(i.ALIQCBS, 0) > 0 OR ISNULL(i.ALIQIBS, 0) > 0) AND ISNULL(i.ALIQIBSMUN, 0) > 0 THEN ROUND(u.U * i.ALIQIBSMUN / 100, 9, 1) ELSE 0 END
  FROM dbo.MOV_ITSAIDA i
  JOIN @itens t ON t.CODITPROD = i.CODITPROD
 CROSS APPLY (SELECT U = CAST(t.VLTOTAL AS numeric(28,15)) / i.QTCOMP,
                     aliq = ISNULL(i.ALIQICM, 0), red = ISNULL(i.ALIQICMRED, 0)) u
 CROSS APPLY (SELECT
        vlbaseicm    = CASE i.CTF WHEN 0 THEN t.VLTOTAL WHEN 20 THEN ROUND(t.VLTOTAL * (100 - u.red) / 100, 2) ELSE 0 END,
        vlicm        = CASE i.CTF WHEN 0  THEN ROUND(t.VLTOTAL * u.aliq / 100, 2, 1)
                                  WHEN 20 THEN ROUND(ROUND(t.VLTOTAL * (100 - u.red) / 100, 2) * u.aliq / 100, 2, 1) ELSE 0 END,
        vlntribut    = CASE i.CTF WHEN 20 THEN t.VLTOTAL - ROUND(t.VLTOTAL * (100 - u.red) / 100, 2) ELSE 0 END,
        vlisento     = CASE i.CTF WHEN 40 THEN t.VLTOTAL ELSE 0 END,
        vloutras     = CASE i.CTF WHEN 60 THEN t.VLTOTAL ELSE 0 END,
        vlbaseicmsf  = CASE i.CTF WHEN 0 THEN ROUND(u.U, 9) WHEN 20 THEN ROUND(u.U * (100 - u.red) / 100, 9) ELSE 0 END,
        vlicmf       = CASE i.CTF WHEN 0 THEN ROUND(u.U * u.aliq / 100, 9) WHEN 20 THEN ROUND(u.U * (100 - u.red) / 100 * u.aliq / 100, 9) ELSE 0 END,
        vlntributf   = CASE i.CTF WHEN 20 THEN ROUND(u.U * u.red / 100, 9) ELSE 0 END,
        vlisentof    = CASE i.CTF WHEN 40 THEN ROUND(u.U, 9) ELSE 0 END,
        vloutrasf    = CASE i.CTF WHEN 60 THEN ROUND(u.U, 9) ELSE 0 END,
        vlicmoperstf = CASE i.CTF WHEN 60 THEN ROUND(u.U * u.aliq / 100, 9) ELSE 0 END
 ) c
 WHERE i.CODFIL = @codfil AND i.TPNOTA = @tpnota AND i.NUMNOTA = @numnota AND i.SERIE = @serie AND i.DTNOTA = @dtnota;

/* ---- Itens do pedido de transferência ---- */
UPDATE it SET
    PRECOUNIT = t.PRECOUNIT,
    PRECOORIG = t.PRECOUNIT,
    VLTOTITEM = t.VLTOTAL
  FROM dbo.MOV_ITPED it
  JOIN @itens t ON t.CODITPROD = it.CODITPROD
 WHERE it.CODFIL = @codfil AND it.TIPOPED = 2 AND it.NUMPEDVEN = @numpedven;

/* ---- Totais da nota e do pedido (mesmas fórmulas do fim da proc) ---- */
UPDATE s SET
    VLMERCAD   = t.vltotal,
    VLTOTAL    = t.vltotal,
    VLBASEICMS = t.vlbaseicms,
    VLICM      = t.vlicm,
    VLOUTRAS   = t.vloutras,
    VLISENTO   = t.vlisento
  FROM dbo.MOV_SAIDA s
 CROSS APPLY (SELECT SUM(i.VLTOTAL) vltotal, SUM(i.VLBASEICMS) vlbaseicms, SUM(i.VLICM) vlicm,
                     SUM(i.VLOUTRAS) vloutras, SUM(i.VLISENTO) vlisento
                FROM dbo.MOV_ITSAIDA i
               WHERE i.CODFIL = s.CODFIL AND i.TPNOTA = s.TPNOTA AND i.NUMNOTA = s.NUMNOTA
                 AND i.SERIE = s.SERIE AND i.DTNOTA = s.DTNOTA) t
 WHERE s.CODFIL = @codfil AND s.TPNOTA = @tpnota AND s.NUMNOTA = @numnota AND s.SERIE = @serie AND s.DTNOTA = @dtnota;

UPDATE p SET
    VLMERCAD      = t.vltotal,
    VLTOTAL       = t.vltotal,
    VLVDVISTA     = t.vltotal,
    VLTOTITEMACUM = t.vltotal
  FROM dbo.MOV_PEDIDO p
 CROSS APPLY (SELECT SUM(i.VLTOTITEM) vltotal FROM dbo.MOV_ITPED i
               WHERE i.CODFIL = p.CODFIL AND i.TIPOPED = p.TIPOPED AND i.NUMPEDVEN = p.NUMPEDVEN) t
 WHERE p.CODFIL = @codfil AND p.TIPOPED = 2 AND p.NUMPEDVEN = @numpedven;

SELECT 'DEPOIS' momento, i.ITEM, i.CODITPROD, i.QTCOMP, i.PRECOUNIT, i.VLTOTITEM, i.VLTOTAL, i.CTF, i.VLBASEICMS, i.VLICM,
       i.VLOUTRAS, i.VLOUTRASF, i.VLICMOPERSTF, i.VLBASECBS, i.VLCBS, s.VLTOTAL nota_total, p.VLTOTAL pedido_total,
       it.PRECOUNIT pedido_preco, it.VLTOTITEM pedido_item_total
  FROM dbo.MOV_ITSAIDA i
  JOIN dbo.MOV_SAIDA s ON s.CODFIL = i.CODFIL AND s.TPNOTA = i.TPNOTA AND s.NUMNOTA = i.NUMNOTA AND s.SERIE = i.SERIE AND s.DTNOTA = i.DTNOTA
  LEFT JOIN dbo.MOV_PEDIDO p ON p.CODFIL = s.CODFIL AND p.TIPOPED = 2 AND p.NUMPEDVEN = s.NUMPEDVEN
  LEFT JOIN dbo.MOV_ITPED it ON it.CODFIL = p.CODFIL AND it.TIPOPED = 2 AND it.NUMPEDVEN = p.NUMPEDVEN AND it.CODITPROD = i.CODITPROD
 WHERE s.CHAVENFE = @chave ORDER BY i.ITEM;

IF @APLICAR = 1
BEGIN
    COMMIT;
    PRINT 'Transferência acertada com o preço da NF-e (COMMIT).';
END
ELSE
BEGIN
    ROLLBACK;
    PRINT 'Simulação: nada gravado (ROLLBACK). Troque @APLICAR para 1 para gravar.';
END
GO
