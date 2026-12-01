/* =====================================================================================================
   Script 50 (27/11/2026) - Devoluções da FIKON com os dados fiscais da venda (livro fiscal)

   Problema: as devoluções integradas pela FIKON (ENT_NOTA/ENT_ITENT, tipo 26, IDENTPROC '...INTEGRADOR FIKON')
   eram gravadas com dados fiscais fixos em SP_FIKON_INTEGRA_ITEM_DEVOLUCAO: CFOP inválida no item
   (CODNATOP 10 / CODNATOPCOMPL 0), CTF 0, alíquota 0, sem PIS/COFINS, CEST e CBS/IBS; no cabeçalho, VLMERCAD 0,
   sem CODCONTR e sem STATUSNFE. As devoluções nativas levam tudo isso da venda e entram no livro.

   O que este script faz (vale para todas as filiais; nada de CFOP/CST fixo nas procs):
     1. FIKON_CFOP_DEVOLUCAO        - de-para CFOP da venda -> CFOP da devolução, carregado com a CFOP mais usada
                                      nas devoluções nativas (ENT_ITENT x ENT_ITNOTASAI x MOV_ITSAIDA).
     2. FIKON_CST_DEVOLUCAO         - de-para CST PIS/COFINS da venda -> da devolução, carregado do mesmo jeito.
     3. SP_FIKON_DEVOLUCAO_DADOS_FISCAIS - preenche os dados fiscais dos itens a partir do item da venda e soma o
                                      cabeçalho. Idempotente. Erro (e rollback de toda a devolução na ApiAcal) se a
                                      CFOP ou o CST da venda não estiver no de-para.
     4. SP_FIKON_ATUALIZA_CABECALHO_DEVOLUCAO - igual à atual + chama a proc acima no final (a ApiAcal já chama
                                      esta proc por último, dentro da mesma transação da devolução).
   O acerto das devoluções já gravadas está no script 51.

   Regras copiadas das devoluções nativas (filial 15, out-nov/2026):
     - CFOP pelo de-para; CTF, alíquota, redução, CEST, origem e CBS/IBS do item da venda;
     - ICMS sobre o total da devolução, pelo CTF da venda (tabela nacional de CST, não é valor de loja):
         00 base = total; 20 base = total x (100 - redução)% truncada e o resto em "não tributado";
         10/30/60/70 (ST) o que não é base vai em "outras"; 40/41 em "isento"; 90 e demais sem ICMS e sem outras;
         valor = base x alíquota; colunas ...F por unidade;
     - PIS/COFINS: CST pelo de-para, % da venda, base e valor por unidade = preço unitário - desconto unitário
       (como o Gemco grava na entrada; sem preço, total / quantidade);
     - CBS/IBS do item: cópia dos valores do item da venda (é o que a devolução nativa faz);
     - cabeçalho: VLMERCAD = soma dos itens, outras/isento/ICMS somados, CBS/IBS = total dos itens x alíquota
       truncado por item, CODCONTR da venda, STATUSNFE 2 (a FIKON
       só envia devolução com NF-e autorizada) e FLCONTINGENCIA 'N'.
   Validação (DEV, 27/11/2026): a proc rodada sobre 200 devoluções NATIVAS das filiais 1, 9, 15 e 19 (224 itens,
   CTF 20/40/60/90) reproduziu CFOP, CTF, alíquota, base/valor de ICMS, outras, isento, não tributado, CST e
   base/valor de PIS/COFINS, CEST, CBS/IBS do item, CODCONTR e STATUSNFE em 221 itens (3 diferenças de centavos ou
   do próprio Gemco). Única aproximação: CBS/IBS do CABEÇALHO (o Gemco ora usa o total, ora base reduzida; em 2026
   é informativo e não entra no livro de ICMS).
   Pode rodar de novo. Guarda a versão atual da proc do cabeçalho em SP_FIKON_ATUALIZA_CABECALHO_DEVOLUCAO_BKP50.
   ===================================================================================================== */

USE [dbgemco]
GO

/* ------------------------------- 1. De-para de CFOP ----------------------------------------------- */
IF OBJECT_ID('dbo.FIKON_CFOP_DEVOLUCAO') IS NULL
BEGIN
    CREATE TABLE dbo.FIKON_CFOP_DEVOLUCAO (
        CODNATOP_SAI      numeric(3,0) NOT NULL,
        CODNATOPCOMPL_SAI numeric(1,0) NOT NULL,
        CODNATOP_ENT      numeric(3,0) NOT NULL,
        CODNATOPCOMPL_ENT numeric(1,0) NOT NULL,
        QTD_HISTORICO     int          NULL,
        DTINCLUSAO        datetime     NOT NULL CONSTRAINT DF_FIKON_CFOP_DEVOLUCAO_DT DEFAULT (GETDATE()),
        CONSTRAINT PK_FIKON_CFOP_DEVOLUCAO PRIMARY KEY (CODNATOP_SAI, CODNATOPCOMPL_SAI)
    );
END
GO

/* ------------------------------- 2. De-para de CST PIS/COFINS ------------------------------------- */
IF OBJECT_ID('dbo.FIKON_CST_DEVOLUCAO') IS NULL
BEGIN
    CREATE TABLE dbo.FIKON_CST_DEVOLUCAO (
        CST_SAI       varchar(2) NOT NULL CONSTRAINT PK_FIKON_CST_DEVOLUCAO PRIMARY KEY,
        CST_ENT       varchar(2) NOT NULL,
        QTD_HISTORICO int        NULL,
        DTINCLUSAO    datetime   NOT NULL CONSTRAINT DF_FIKON_CST_DEVOLUCAO_DT DEFAULT (GETDATE())
    );
END
GO

-- Carga pelo histórico das devoluções nativas (as da FIKON ficam fora). Só inclui o que ainda não existe.
WITH h AS (
    SELECT s.CODNATOP sai_n, s.CODNATOPCOMPL sai_c, e.CODNATOP ent_n, e.CODNATOPCOMPL ent_c, COUNT(*) qt
      FROM dbo.ENT_ITENT e WITH (NOLOCK)
      JOIN dbo.ENT_NOTA n WITH (NOLOCK) ON n.CODFIL = e.CODFIL AND n.TPNOTA = e.TPNOTA AND n.NUMNOTA = e.NUMNOTA
                                       AND n.SERIE = e.SERIE AND n.CODREMET = e.CODREMET AND n.DTNOTA = e.DTNOTA
      JOIN dbo.ENT_ITNOTASAI x WITH (NOLOCK) ON x.CODFIL = e.CODFIL AND x.TPNOTA = e.TPNOTA AND x.NUMNOTA = e.NUMNOTA
                                            AND x.SERIE = e.SERIE AND x.CODREMET = e.CODREMET AND x.CODITPROD = e.CODITPROD AND x.ITEM = e.ITEM
      JOIN dbo.MOV_ITSAIDA s WITH (NOLOCK) ON s.CODFIL = x.CODFILSAI AND s.TPNOTA = x.TPNOTASAI AND s.NUMNOTA = x.NUMNOTASAI
                                          AND s.SERIE = x.SERIESAI AND s.DTNOTA = x.DTNOTASAI AND s.CODITPROD = x.CODITPROD AND s.ITEM = x.ITEM
     WHERE e.DTNOTA >= DATEADD(year, -2, GETDATE())
       AND ISNULL(n.IDENTPROC, '') NOT LIKE '%INTEGRADOR FIKON%'
       AND s.CODNATOP IS NOT NULL AND s.CODNATOPCOMPL IS NOT NULL AND e.CODNATOP IS NOT NULL AND e.CODNATOPCOMPL IS NOT NULL
     GROUP BY s.CODNATOP, s.CODNATOPCOMPL, e.CODNATOP, e.CODNATOPCOMPL
), r AS (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY sai_n, sai_c ORDER BY qt DESC) rn FROM h
)
INSERT INTO dbo.FIKON_CFOP_DEVOLUCAO (CODNATOP_SAI, CODNATOPCOMPL_SAI, CODNATOP_ENT, CODNATOPCOMPL_ENT, QTD_HISTORICO)
SELECT r.sai_n, r.sai_c, r.ent_n, r.ent_c, r.qt
  FROM r
 WHERE r.rn = 1
   AND NOT EXISTS (SELECT 1 FROM dbo.FIKON_CFOP_DEVOLUCAO d WHERE d.CODNATOP_SAI = r.sai_n AND d.CODNATOPCOMPL_SAI = r.sai_c);
GO

WITH h AS (
    SELECT s.CSTPIS sai, e.CSTPIS ent, COUNT(*) qt
      FROM dbo.ENT_ITENT e WITH (NOLOCK)
      JOIN dbo.ENT_NOTA n WITH (NOLOCK) ON n.CODFIL = e.CODFIL AND n.TPNOTA = e.TPNOTA AND n.NUMNOTA = e.NUMNOTA
                                       AND n.SERIE = e.SERIE AND n.CODREMET = e.CODREMET AND n.DTNOTA = e.DTNOTA
      JOIN dbo.ENT_ITNOTASAI x WITH (NOLOCK) ON x.CODFIL = e.CODFIL AND x.TPNOTA = e.TPNOTA AND x.NUMNOTA = e.NUMNOTA
                                            AND x.SERIE = e.SERIE AND x.CODREMET = e.CODREMET AND x.CODITPROD = e.CODITPROD AND x.ITEM = e.ITEM
      JOIN dbo.MOV_ITSAIDA s WITH (NOLOCK) ON s.CODFIL = x.CODFILSAI AND s.TPNOTA = x.TPNOTASAI AND s.NUMNOTA = x.NUMNOTASAI
                                          AND s.SERIE = x.SERIESAI AND s.DTNOTA = x.DTNOTASAI AND s.CODITPROD = x.CODITPROD AND s.ITEM = x.ITEM
     WHERE e.DTNOTA >= DATEADD(year, -2, GETDATE())
       AND ISNULL(n.IDENTPROC, '') NOT LIKE '%INTEGRADOR FIKON%'
       AND s.CSTPIS IS NOT NULL AND e.CSTPIS IS NOT NULL
     GROUP BY s.CSTPIS, e.CSTPIS
), r AS (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY sai ORDER BY qt DESC) rn FROM h
)
INSERT INTO dbo.FIKON_CST_DEVOLUCAO (CST_SAI, CST_ENT, QTD_HISTORICO)
SELECT LTRIM(RTRIM(r.sai)), LTRIM(RTRIM(r.ent)), r.qt
  FROM r
 WHERE r.rn = 1
   AND NOT EXISTS (SELECT 1 FROM dbo.FIKON_CST_DEVOLUCAO d WHERE d.CST_SAI = LTRIM(RTRIM(r.sai)));
GO

/* ------------------------------- 3. Dados fiscais da devolução ------------------------------------ */
CREATE OR ALTER PROCEDURE dbo.SP_FIKON_DEVOLUCAO_DADOS_FISCAIS
    @codfil   int,
    @tpnota   numeric(3,0),
    @codremet numeric(15,0),
    @serie    varchar(3),
    @numnota  numeric(9,0),
    @dtnota   date
AS
-- Script 50: dados fiscais dos itens da devolução a partir do item da venda (ENT_ITNOTASAI -> MOV_ITSAIDA) e
-- totais do cabeçalho. De-para em FIKON_CFOP_DEVOLUCAO / FIKON_CST_DEVOLUCAO. Pode rodar de novo.
BEGIN
    SET NOCOUNT ON;
    DECLARE @msg varchar(1000);

    -- itens sem venda vinculada ou com CFOP/CST da venda fora do de-para: erro (a ApiAcal desfaz a devolução)
    SELECT @msg = STUFF((
        SELECT '; item ' + CONVERT(varchar(12), e.CODITPROD) +
               CASE WHEN s.CODITPROD IS NULL THEN ' sem item da venda vinculado (ENT_ITNOTASAI)'
                    WHEN d.CODNATOP_SAI IS NULL THEN ' CFOP da venda ' + CONVERT(varchar(3), s.CODNATOP) + CONVERT(varchar(1), s.CODNATOPCOMPL) + ' sem de-para em FIKON_CFOP_DEVOLUCAO'
                    ELSE ' CST PIS/COFINS da venda ' + ISNULL(s.CSTPIS, '-') + '/' + ISNULL(s.CSTCOFINS, '-') + ' sem de-para em FIKON_CST_DEVOLUCAO' END
          FROM dbo.ENT_ITENT e
          LEFT JOIN dbo.ENT_ITNOTASAI x ON x.CODFIL = e.CODFIL AND x.TPNOTA = e.TPNOTA AND x.NUMNOTA = e.NUMNOTA AND x.SERIE = e.SERIE
                                       AND x.CODREMET = e.CODREMET AND x.CODITPROD = e.CODITPROD AND x.ITEM = e.ITEM
          LEFT JOIN dbo.MOV_ITSAIDA s ON s.CODFIL = x.CODFILSAI AND s.TPNOTA = x.TPNOTASAI AND s.NUMNOTA = x.NUMNOTASAI
                                     AND s.SERIE = x.SERIESAI AND s.DTNOTA = x.DTNOTASAI AND s.CODITPROD = x.CODITPROD AND s.ITEM = x.ITEM
          LEFT JOIN dbo.FIKON_CFOP_DEVOLUCAO d ON d.CODNATOP_SAI = s.CODNATOP AND d.CODNATOPCOMPL_SAI = s.CODNATOPCOMPL
          LEFT JOIN dbo.FIKON_CST_DEVOLUCAO cp ON cp.CST_SAI = LTRIM(RTRIM(s.CSTPIS))
          LEFT JOIN dbo.FIKON_CST_DEVOLUCAO cc ON cc.CST_SAI = LTRIM(RTRIM(s.CSTCOFINS))
         WHERE e.CODFIL = @codfil AND e.TPNOTA = @tpnota AND e.CODREMET = @codremet AND e.SERIE = @serie
           AND e.NUMNOTA = @numnota AND e.DTNOTA = @dtnota
           AND (s.CODITPROD IS NULL OR d.CODNATOP_SAI IS NULL
                OR (s.CSTPIS IS NOT NULL AND cp.CST_SAI IS NULL) OR (s.CSTCOFINS IS NOT NULL AND cc.CST_SAI IS NULL))
        FOR XML PATH('')), 1, 2, '');
    IF @msg IS NOT NULL
    BEGIN
        SET @msg = LEFT('Devolução ' + CONVERT(varchar(12), @numnota) + ' série ' + @serie + ' filial ' + CONVERT(varchar(5), @codfil) + ': ' + @msg, 1000);
        RAISERROR(@msg, 16, 1);
        RETURN;
    END

    -- itens
    UPDATE e SET
        CODNATOP       = d.CODNATOP_ENT,
        CODNATOPCOMPL  = d.CODNATOPCOMPL_ENT,
        CTF            = s.CTF,
        ALIQICM        = ISNULL(s.ALIQICM, 0),
        ALIQICMRED     = ISNULL(s.ALIQICMRED, 0),
        ALIQICMSUB     = ISNULL(s.ALIQICMSUB, 0),
        ALIQICMSUBUF   = ISNULL(s.ALIQICMSUBUF, 0),
        VLBASEICMS     = c.base_icm,
        VLICM          = c.vl_icm,
        VLBASEICMSF    = CASE WHEN e.QTCOMP <> 0 THEN ROUND(c.base_icm / e.QTCOMP, 4) ELSE 0 END,
        VLICMF         = CASE WHEN e.QTCOMP <> 0 THEN ROUND(c.vl_icm / e.QTCOMP, 4) ELSE 0 END,
        VLOUTRAS       = c.outras,
        VLOUTRASF      = CASE WHEN e.QTCOMP <> 0 THEN ROUND(c.outras / e.QTCOMP, 4) ELSE 0 END,
        VLISENTO       = c.isento,
        VLISENTOF      = CASE WHEN e.QTCOMP <> 0 THEN ROUND(c.isento / e.QTCOMP, 4) ELSE 0 END,
        VLNTRIBUT      = c.ntribut,
        VLNTRIBUTF     = CASE WHEN e.QTCOMP <> 0 THEN ROUND(c.ntribut / e.QTCOMP, 4) ELSE 0 END,
        CSTPIS         = cp.CST_ENT,
        CSTCOFINS      = cc.CST_ENT,
        PPIS           = ISNULL(s.PPIS, 0),
        PCONTSOC       = ISNULL(s.PCONTSOC, 0),
        VLBASEPIS      = c.preco_liq,                                   -- por unidade, como o Gemco grava na entrada
        VLBASECOFINS   = c.preco_liq,
        VLPIS          = ROUND(c.preco_liq * ISNULL(s.PPIS, 0) / 100, 4),
        VLCOFINS       = ROUND(c.preco_liq * ISNULL(s.PCONTSOC, 0) / 100, 4),
        CEST           = s.CEST,
        ORIGEMPROD     = ISNULL(s.ORIGEMPROD, e.ORIGEMPROD),
        CLASTRIBCBS    = s.CLASTRIBCBS,
        CLASTRIBIBS    = s.CLASTRIBIBS,
        CSTCBS         = s.CSTCBS,
        CSTIBS         = s.CSTIBS,
        ALIQCBS        = ISNULL(s.ALIQCBS, 0),
        ALIQIBS        = ISNULL(s.ALIQIBS, 0),
        ALIQIBSMUN     = ISNULL(s.ALIQIBSMUN, 0),
        -- CBS/IBS: a devolução nativa copia os valores do item da venda como estão (conferido no histórico)
        VLBASECBS      = ISNULL(s.VLBASECBS, 0),
        VLBASEIBS      = ISNULL(s.VLBASEIBS, 0),
        VLBASEIBSMUN   = ISNULL(s.VLBASEIBSMUN, 0),
        VLCBS          = ISNULL(s.VLCBS, 0),
        VLIBS          = ISNULL(s.VLIBS, 0),
        VLIBSMUN       = ISNULL(s.VLIBSMUN, 0)
      FROM dbo.ENT_ITENT e
      JOIN dbo.ENT_ITNOTASAI x ON x.CODFIL = e.CODFIL AND x.TPNOTA = e.TPNOTA AND x.NUMNOTA = e.NUMNOTA AND x.SERIE = e.SERIE
                              AND x.CODREMET = e.CODREMET AND x.CODITPROD = e.CODITPROD AND x.ITEM = e.ITEM
      JOIN dbo.MOV_ITSAIDA s ON s.CODFIL = x.CODFILSAI AND s.TPNOTA = x.TPNOTASAI AND s.NUMNOTA = x.NUMNOTASAI
                            AND s.SERIE = x.SERIESAI AND s.DTNOTA = x.DTNOTASAI AND s.CODITPROD = x.CODITPROD AND s.ITEM = x.ITEM
      JOIN dbo.FIKON_CFOP_DEVOLUCAO d ON d.CODNATOP_SAI = s.CODNATOP AND d.CODNATOPCOMPL_SAI = s.CODNATOPCOMPL
      LEFT JOIN dbo.FIKON_CST_DEVOLUCAO cp ON cp.CST_SAI = LTRIM(RTRIM(s.CSTPIS))
      LEFT JOIN dbo.FIKON_CST_DEVOLUCAO cc ON cc.CST_SAI = LTRIM(RTRIM(s.CSTCOFINS))
     CROSS APPLY (
        -- base de ICMS sobre o total da devolução, pelo CTF da venda (00 integral, 20/70 com redução, truncada como o Gemco)
        SELECT total    = ISNULL(e.VLTOTAL, 0),
               base_icm = CASE WHEN s.CTF = 0         THEN ISNULL(e.VLTOTAL, 0)
                               WHEN s.CTF IN (20, 70) THEN ROUND(ISNULL(e.VLTOTAL, 0) * (100 - ISNULL(s.ALIQICMRED, 0)) / 100, 2, 1)
                               ELSE 0 END,
               -- preço líquido por unidade (base de PIS/COFINS na entrada): preço - desconto unitário quando isso
               -- fecha com o total do item; senão (desconto gravado em outro campo, ou sem preço) total / quantidade
               preco_liq = CASE WHEN e.PRECOUNIT IS NOT NULL
                                 AND ABS((e.PRECOUNIT - ISNULL(e.VLDESCONTO, 0)) * e.QTCOMP - ISNULL(e.VLTOTAL, 0)) <= 0.01 * ABS(e.QTCOMP) + 0.01
                                THEN ROUND(e.PRECOUNIT - ISNULL(e.VLDESCONTO, 0), 2)
                                WHEN e.QTCOMP <> 0 THEN ROUND(ISNULL(e.VLTOTAL, 0) / e.QTCOMP, 2)
                                ELSE 0 END
     ) b
     CROSS APPLY (
        SELECT base_icm  = b.base_icm,
               vl_icm    = ROUND(b.base_icm * ISNULL(s.ALIQICM, 0) / 100, 2),
               outras    = CASE WHEN s.CTF IN (10, 30, 60, 70) THEN b.total - b.base_icm ELSE 0 END,  -- ST
               isento    = CASE WHEN s.CTF IN (40, 41)         THEN b.total ELSE 0 END,
               ntribut   = CASE WHEN s.CTF = 20                THEN b.total - b.base_icm ELSE 0 END,  -- parte reduzida
               preco_liq = b.preco_liq
     ) c
     WHERE e.CODFIL = @codfil AND e.TPNOTA = @tpnota AND e.CODREMET = @codremet AND e.SERIE = @serie
       AND e.NUMNOTA = @numnota AND e.DTNOTA = @dtnota;

    -- cabeçalho
    UPDATE n SET
        VLMERCAD       = t.vltotal,
        VLOUTRAS       = t.outras,
        VLISENTO       = t.isento,
        VLBASEICMS     = t.base_icm,
        VLICM          = t.vl_icm,
        VLBASECBS      = t.base_cbs,
        VLBASEIBS      = t.base_ibs,
        VLBASEIBSMUN   = 0,
        VLCBS          = t.vl_cbs,
        VLIBS          = t.vl_ibs,
        VLIBSMUN       = 0,
        CODCONTR       = ISNULL(v.CODCONTR, n.CODCONTR),
        STATUSNFE      = CASE WHEN n.CHAVENFE IS NOT NULL AND n.STATUS <> 9 THEN 2 ELSE n.STATUSNFE END,
        FLCONTINGENCIA = CASE WHEN n.CHAVENFE IS NOT NULL THEN ISNULL(n.FLCONTINGENCIA, 'N') ELSE n.FLCONTINGENCIA END
      FROM dbo.ENT_NOTA n
     CROSS APPLY (
        SELECT vltotal = ISNULL(SUM(e.VLTOTAL), 0), outras = ISNULL(SUM(e.VLOUTRAS), 0), isento = ISNULL(SUM(e.VLISENTO), 0),
               base_icm = ISNULL(SUM(e.VLBASEICMS), 0), vl_icm = ISNULL(SUM(e.VLICM), 0),
               -- CBS/IBS no cabeçalho como o Gemco grava: base = total dos itens com CST, valor = soma por item truncada
               base_cbs = ISNULL(SUM(CASE WHEN e.CSTCBS IS NOT NULL THEN e.VLTOTAL ELSE 0 END), 0),
               base_ibs = ISNULL(SUM(CASE WHEN e.CSTIBS IS NOT NULL THEN e.VLTOTAL ELSE 0 END), 0),
               vl_cbs   = ISNULL(SUM(CASE WHEN e.CSTCBS IS NOT NULL THEN ROUND(e.VLTOTAL * ISNULL(e.ALIQCBS, 0) / 100, 2, 1) ELSE 0 END), 0),
               vl_ibs   = ISNULL(SUM(CASE WHEN e.CSTIBS IS NOT NULL THEN ROUND(e.VLTOTAL * ISNULL(e.ALIQIBS, 0) / 100, 2, 1) ELSE 0 END), 0)
          FROM dbo.ENT_ITENT e
         WHERE e.CODFIL = n.CODFIL AND e.TPNOTA = n.TPNOTA AND e.CODREMET = n.CODREMET AND e.SERIE = n.SERIE
           AND e.NUMNOTA = n.NUMNOTA AND e.DTNOTA = n.DTNOTA
     ) t
     OUTER APPLY (
        SELECT TOP (1) ms.CODCONTR
          FROM dbo.ENT_NOTASAI ns
          JOIN dbo.MOV_SAIDA ms ON ms.CODFIL = ns.CODFILSAI AND ms.TPNOTA = ns.TPNOTASAI AND ms.NUMNOTA = ns.NUMNOTASAI
                               AND ms.SERIE = ns.SERIESAI AND ms.DTNOTA = ns.DTNOTASAI
         WHERE ns.CODFIL = n.CODFIL AND ns.TPNOTA = n.TPNOTA AND ns.CODREMET = n.CODREMET AND ns.SERIE = n.SERIE
           AND ns.NUMNOTA = n.NUMNOTA AND ns.DTNOTA = n.DTNOTA
         ORDER BY CASE WHEN ms.STATUS = 9 THEN 1 ELSE 0 END
     ) v
     WHERE n.CODFIL = @codfil AND n.TPNOTA = @tpnota AND n.CODREMET = @codremet AND n.SERIE = @serie
       AND n.NUMNOTA = @numnota AND n.DTNOTA = @dtnota;
END
GO

/* ------------------------------- 4. Proc do cabeçalho (chamada pela ApiAcal no fim) --------------- */
IF OBJECT_ID('dbo.SP_FIKON_ATUALIZA_CABECALHO_DEVOLUCAO_BKP50') IS NULL
BEGIN
    DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_ATUALIZA_CABECALHO_DEVOLUCAO'));
    SET @def = STUFF(@def, CHARINDEX('SP_FIKON_ATUALIZA_CABECALHO_DEVOLUCAO', @def), LEN('SP_FIKON_ATUALIZA_CABECALHO_DEVOLUCAO'),
                     'SP_FIKON_ATUALIZA_CABECALHO_DEVOLUCAO_BKP50');
    EXEC (@def);
END
GO

CREATE OR ALTER PROC [dbo].[SP_FIKON_ATUALIZA_CABECALHO_DEVOLUCAO]
 @chavenfe varchar(44)

 as

-- script 24 (18/11/2026): a nota de saida vem da ENT_NOTASAI pela chave completa da devolucao e com a SERIE DA
-- VENDA (SERIESAI). Antes lia a coluna SERIE (serie da devolucao): o OBSFISCAL saia "SERIE: 2" e o status da
-- venda nao era atualizado (venda devolvida por inteiro ficava 7 em vez de 8). O total dos itens tambem passa
-- a filtrar remetente e serie, e o VALOR do OBSFISCAL e o total da venda, como nas devolucoes do Gemco.
-- script 50 (27/11/2026): no final, SP_FIKON_DEVOLUCAO_DADOS_FISCAIS preenche CFOP, CTF, ICMS, PIS/COFINS, CEST e
-- CBS/IBS dos itens a partir da venda e os totais/CODCONTR/STATUSNFE do cabecalho (antes ficavam fixos/vazios e a
-- devolucao nao entrava no livro fiscal). Versao anterior: SP_FIKON_ATUALIZA_CABECALHO_DEVOLUCAO_BKP50.

 declare @numnota numeric(12,0)
 declare @codfil int
 declare @tpnota varchar(3)
 declare @dtnota date
 declare @vltotal numeric(15,2)
 declare @serie varchar(3)
 declare @codremet numeric(12,0)
 declare @status int
 declare @codfilsai int
 declare @numnotasai numeric(15,0)
 declare @seriesai varchar(3)
 declare @tpnotasai varchar(3)
 declare @dtnotasai date
 declare @vlvenda numeric(15,2)


 select @numnota = numnota, @codfil = codfil, @tpnota = TPNOTA, @dtnota = dtnota, @serie = serie, @codremet = CODREMET
   from ent_nota
  where chavenfe = @chavenfe and TPNOTA = 26

 if @numnota is null
 begin
    raiserror('SP_FIKON_ATUALIZA_CABECALHO_DEVOLUCAO: devolucao com a chave %s nao encontrada na ENT_NOTA.', 16, 1, @chavenfe)
    return
 end

 select @vltotal = sum(VLTOTAL)
   from ENT_ITENT
  where CODFIL = @codfil and TPNOTA = @tpnota and CODREMET = @codremet and SERIE = @serie
    and DTNOTA = @dtnota and NUMNOTA = @numnota

 select @numnotasai = NUMNOTASAI, @seriesai = SERIESAI, @tpnotasai = TPNOTASAI, @codfilsai = CODFILSAI, @dtnotasai = DTNOTASAI
   from ENT_NOTASAI
  where CODFIL = @codfil and TPNOTA = @tpnota and CODREMET = @codremet and SERIE = @serie
    and DTNOTA = @dtnota and NUMNOTA = @numnota

 select @vlvenda = VLTOTAL
   from MOV_SAIDA
  where CODFIL = @codfilsai and TPNOTA = @tpnotasai and NUMNOTA = @numnotasai and SERIE = @seriesai and DTNOTA = @dtnotasai

 update ENT_NOTA
    set VLTOTAL = @vltotal,
        OBSFISCAL = 'NF: ' + CONVERT(varchar, @numnotasai) + ' SERIE: ' + @seriesai + ' DT: ' + CONVERT(varchar, @dtnotasai, 103)
                  + ' VALOR: ' + replace(convert(varchar, isnull(@vlvenda, @vltotal)), '.', ',')
  where CHAVENFE = @chavenfe and TPNOTA = 26

 if (SELECT sum(QTCOMP) - sum(isnull(QTDEVOL, 0)) FROM MOV_ITSAIDA WHERE CODFIL = @codfilsai AND TPNOTA = @tpnotasai AND NUMNOTA = @numnotasai AND SERIE = @seriesai AND DTNOTA = @dtnotasai) > 0
    set @status = 7
 else
    set @status = 8

 UPDATE MOV_SAIDA WITH (READCOMMITTED) SET STATUS = @status
  WHERE CODFIL = @codfilsai AND TPNOTA = @tpnotasai AND NUMNOTA = @numnotasai AND SERIE = @seriesai AND DTNOTA = @dtnotasai

 -- script 50: dados fiscais a partir da venda (erro aqui desfaz a devolucao inteira na ApiAcal)
 exec dbo.SP_FIKON_DEVOLUCAO_DADOS_FISCAIS @codfil, @tpnota, @codremet, @serie, @numnota, @dtnota
GO

SELECT 'CFOP' de_para, CONVERT(varchar(3), CODNATOP_SAI) + CONVERT(varchar(1), CODNATOPCOMPL_SAI) venda,
       CONVERT(varchar(3), CODNATOP_ENT) + CONVERT(varchar(1), CODNATOPCOMPL_ENT) devolucao, QTD_HISTORICO
  FROM dbo.FIKON_CFOP_DEVOLUCAO
UNION ALL
SELECT 'CST PIS/COFINS', CST_SAI, CST_ENT, QTD_HISTORICO FROM dbo.FIKON_CST_DEVOLUCAO
ORDER BY 1, 2;
GO
