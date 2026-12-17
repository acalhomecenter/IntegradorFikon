/*
  56 - Transferência NF-e 21 série 1 (TPNOTA 144) da filial 502 para a filial 5: data de 04/11 para 30/10/2026
  Base: PRODUÇÃO (SQLPROD), banco dbgemco.  01/12/2026

  A NF-e foi emitida pela FIKON em 30/10/2026: a chave 2326 10 ... indica outubro. No Gemco ela entrou em 04/11.
  A transferência foi feita no Gemco como nota 932 (TPNOTA 628) e depois renumerada para 21/144 pela
  SP_FIKON_AJUSTAR_TRANSFERENCIA. Pedido 14105236. Valor R$ 20.151,82, 46 itens.

  O que muda (tudo vai para 30/10/2026; quando o campo guarda hora, a hora é mantida):
    MOV_SAIDA      (1)  DTNOTA, DTEMISSAO, DATENT, DTATUEST (hora mantida), HRHORA (hora mantida)
    MOV_ITSAIDA   (46)  DTNOTA, DTATUEST (hora mantida), HRHORA (hora mantida)
    FIS_REGSAIDAS (46)  DTNOTA, DATA, DATENT          (registro de saídas do livro fiscal)
    MOV_ITPED     (46)  DTNOTA                         (itens do pedido 14105236)
    ENT_NOTASAI    (1)  DTNOTASAI                      (entrada na filial 5 -> referência da nota de saída)
    ENT_NOTA       (1)  DTEMISSAO, DTNOTASAI           (entrada 21/143 da filial 5)

  O que NÃO muda:
    - Entrada na filial 5 (ENT_NOTA/ENT_ITENT): DTNOTA e DTATUEST continuam 11/11/2026, que é a data de recebimento.
    - Contabilidade (CTB_MOVANALITICO, lote "GS 1490029" de 04/11/2026, 2 lançamentos de R$ 20.151,82): mudar a
      data tira os lançamentos do lote do dia. Isso fica com a contabilidade (estorno ou nova contabilização da data).
    - MOV_ITPED com NUMNOTA 932 / TPNOTA 628: são o número antigo, de antes da renumeração. O script não mexe.

  Conferido antes:
    - Não existe nota 21/144/1 da filial 502 em 30/10 (sem conflito de chave).
    - Triggers de UPDATE: nenhuma mexe em estoque (CAD_PRODLOC). A da MOV_ITSAIDA só atualiza estatística
      (EST_PROD) quando INSERTED e DELETED têm a mesma DTNOTA, e o TPNOTA 144 não é de venda (FLVENDA 'N').
      As outras só gravam replicação (INT_SNAPSHOT).
    - Sem extrato de produto (MOV_EXTRATOPROD) desta saída.

  Segurança:
    - Guarda cópia das linhas antes da troca nas tabelas dbo.BKP56_* (para voltar, se precisar).
    - Tudo numa transação. Cada UPDATE confere a quantidade de linhas esperada; se alguma não bater, nada é gravado.
    - Se a nota já estiver em 30/10 (script rodado de novo), nada é feito.

  Como rodar: SSMS, conectado na PRODUÇÃO, banco dbgemco, executar o script INTEIRO (F5).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @codfil   numeric(5,0) = 502,
        @tpnota   numeric(3,0) = 144,
        @numnota  numeric(12,0) = 21,
        @serie    varchar(3)   = '1',
        @pedido   numeric(12,0) = 14105236,
        @chave    varchar(44)  = '23261007201916001716550010000000211079920052',
        @de       datetime     = '2026-11-04',
        @para     datetime     = '2026-10-30';
DECLARE @dias int = DATEDIFF(day, @de, @para);   -- -5: usado nos campos com hora
DECLARE @n int;

IF EXISTS (SELECT 1 FROM dbo.MOV_SAIDA WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND NUMNOTA = @numnota AND SERIE = @serie AND DTNOTA = @para)
BEGIN
    PRINT 'A nota 21/144 da filial 502 ja esta em 30/10/2026. Nada a fazer.';
    RETURN;
END

IF NOT EXISTS (SELECT 1 FROM dbo.MOV_SAIDA WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND NUMNOTA = @numnota AND SERIE = @serie
                                          AND DTNOTA = @de AND CHAVENFE = @chave AND NUMPEDVEN = @pedido)
BEGIN
    RAISERROR('Nota 21/144 serie 1 da filial 502 em 04/11/2026 (chave e pedido conferidos) nao encontrada. Nada alterado.', 16, 1);
    RETURN;
END

/* ---------- 1. Cópia das linhas antes da troca ---------- */
IF OBJECT_ID('dbo.BKP56_MOV_SAIDA') IS NULL
BEGIN
    SELECT * INTO dbo.BKP56_MOV_SAIDA     FROM dbo.MOV_SAIDA     WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND NUMNOTA = @numnota AND SERIE = @serie AND DTNOTA = @de;
    SELECT * INTO dbo.BKP56_MOV_ITSAIDA   FROM dbo.MOV_ITSAIDA   WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND NUMNOTA = @numnota AND SERIE = @serie AND DTNOTA = @de;
    SELECT * INTO dbo.BKP56_FIS_REGSAIDAS FROM dbo.FIS_REGSAIDAS WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND NUMNOTA = @numnota AND DTNOTA = @de;
    SELECT * INTO dbo.BKP56_MOV_ITPED     FROM dbo.MOV_ITPED     WHERE NUMPEDVEN = @pedido AND DTNOTA = @de;
    SELECT * INTO dbo.BKP56_ENT_NOTASAI   FROM dbo.ENT_NOTASAI   WHERE CODFILSAI = @codfil AND TPNOTASAI = @tpnota AND NUMNOTASAI = @numnota AND SERIESAI = @serie AND DTNOTASAI = @de;
    SELECT * INTO dbo.BKP56_ENT_NOTA      FROM dbo.ENT_NOTA      WHERE CHAVENFE = @chave;
    PRINT 'Copias guardadas nas tabelas dbo.BKP56_*.';
END

/* ---------- 2. Troca das datas ---------- */
BEGIN TRAN;

UPDATE dbo.MOV_SAIDA
   SET DTNOTA = @para, DTEMISSAO = @para, DATENT = @para,
       DTATUEST = DATEADD(day, @dias, DTATUEST), HRHORA = DATEADD(day, @dias, HRHORA)
 WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND NUMNOTA = @numnota AND SERIE = @serie AND DTNOTA = @de;
SET @n = @@ROWCOUNT;
IF @n <> 1 BEGIN ROLLBACK; RAISERROR('MOV_SAIDA: %d linhas (esperado 1). Nada gravado.', 16, 1, @n); RETURN; END

UPDATE dbo.MOV_ITSAIDA
   SET DTNOTA = @para, DTATUEST = DATEADD(day, @dias, DTATUEST), HRHORA = DATEADD(day, @dias, HRHORA)
 WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND NUMNOTA = @numnota AND SERIE = @serie AND DTNOTA = @de;
SET @n = @@ROWCOUNT;
IF @n <> 46 BEGIN ROLLBACK; RAISERROR('MOV_ITSAIDA: %d linhas (esperado 46). Nada gravado.', 16, 1, @n); RETURN; END

UPDATE dbo.FIS_REGSAIDAS
   SET DTNOTA = @para,
       DATA   = CASE WHEN DATA   = @de THEN @para ELSE DATA   END,
       DATENT = CASE WHEN DATENT = @de THEN @para ELSE DATENT END
 WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND NUMNOTA = @numnota AND DTNOTA = @de;
SET @n = @@ROWCOUNT;
IF @n <> 46 BEGIN ROLLBACK; RAISERROR('FIS_REGSAIDAS: %d linhas (esperado 46). Nada gravado.', 16, 1, @n); RETURN; END

UPDATE dbo.MOV_ITPED
   SET DTNOTA = @para
 WHERE NUMPEDVEN = @pedido AND DTNOTA = @de;
SET @n = @@ROWCOUNT;
IF @n <> 46 BEGIN ROLLBACK; RAISERROR('MOV_ITPED: %d linhas (esperado 46). Nada gravado.', 16, 1, @n); RETURN; END

UPDATE dbo.ENT_NOTASAI
   SET DTNOTASAI = @para
 WHERE CODFILSAI = @codfil AND TPNOTASAI = @tpnota AND NUMNOTASAI = @numnota AND SERIESAI = @serie AND DTNOTASAI = @de;
SET @n = @@ROWCOUNT;
IF @n <> 1 BEGIN ROLLBACK; RAISERROR('ENT_NOTASAI: %d linhas (esperado 1). Nada gravado.', 16, 1, @n); RETURN; END

UPDATE dbo.ENT_NOTA
   SET DTEMISSAO = @para, DTNOTASAI = @para
 WHERE CHAVENFE = @chave AND DTEMISSAO = @de AND DTNOTASAI = @de;
SET @n = @@ROWCOUNT;
IF @n <> 1 BEGIN ROLLBACK; RAISERROR('ENT_NOTA: %d linhas (esperado 1). Nada gravado.', 16, 1, @n); RETURN; END

COMMIT;
PRINT 'Datas trocadas para 30/10/2026.';

/* ---------- 3. Conferência ---------- */
SELECT 'MOV_SAIDA' AS TABELA, COUNT(*) AS LINHAS, MIN(DTNOTA) AS DTNOTA, MIN(DTEMISSAO) AS DTEMISSAO, MIN(DTATUEST) AS DTATUEST
  FROM dbo.MOV_SAIDA WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND NUMNOTA = @numnota AND SERIE = @serie AND DTNOTA = @para
UNION ALL
SELECT 'MOV_ITSAIDA', COUNT(*), MIN(DTNOTA), NULL, MIN(DTATUEST)
  FROM dbo.MOV_ITSAIDA WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND NUMNOTA = @numnota AND SERIE = @serie AND DTNOTA = @para
UNION ALL
SELECT 'FIS_REGSAIDAS', COUNT(*), MIN(DTNOTA), MIN(DATA), NULL
  FROM dbo.FIS_REGSAIDAS WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND NUMNOTA = @numnota AND DTNOTA = @para
UNION ALL
SELECT 'MOV_ITPED', COUNT(*), MIN(DTNOTA), NULL, NULL
  FROM dbo.MOV_ITPED WHERE NUMPEDVEN = @pedido AND DTNOTA = @para
UNION ALL
SELECT 'ENT_NOTASAI', COUNT(*), MIN(DTNOTASAI), NULL, NULL
  FROM dbo.ENT_NOTASAI WHERE CODFILSAI = @codfil AND TPNOTASAI = @tpnota AND NUMNOTASAI = @numnota AND DTNOTASAI = @para
UNION ALL
SELECT 'ENT_NOTA (fil 5)', COUNT(*), MIN(DTNOTA), MIN(DTEMISSAO), MIN(DTATUEST)
  FROM dbo.ENT_NOTA WHERE CHAVENFE = @chave;
