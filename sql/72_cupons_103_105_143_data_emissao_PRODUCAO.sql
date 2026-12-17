/*
  72 - Data dos cupons FIKON 103/U05, 105/U05 e 143/U06 (filial 15) para a data real de emissão  -  16/12/2026
  Base: PRODUÇÃO (SQLPROD), banco dbgemco.

  São as 3 vendas com NFC-e "Enviada com Sucesso após Contingência" que o monitor de vendas não pegava (scratchpad 7,
  16/12/2026). Entraram no Gemco em 16/12 com DTNOTA/DTEMISSAO/DATENT do dia do envio:
    - 103 / U05: emitido em 25/11/2026 17:01 -> chave 23261107201916001392650050000001039040615376
    - 105 / U05: emitido em 25/11/2026 17:11 -> chave 23261107201916001392650050000001059057280962
    - 143 / U06: emitido em 14/12/2026 12:17 -> chave 23261207201916001392650060000001439081250823
  A ApiAcal já manda data + hora (o HRHORA e o DTATUEST da MOV_SAIDA e o HRHORA da MOV_ITSAIDA estão certos);
  a SP_FIKON_INTEGRA_CUPOM_MOV_SAIDA de produção ainda usa getdate() para DTNOTA/DTEMISSAO (correção: script 66).

  O que este script muda (103 e 105: -21 dias; 143: -2 dias). HRHORA não muda (já está certo):
    MOV_SAIDA   : DTNOTA, DTEMISSAO, DATENT                     (1 linha por cupom)
    MOV_ITSAIDA : DTNOTA, DTATUEST (mantém a hora)               (103: 1, 105: 1, 143: 3)
    CXA_LANCTO  : DATENT, DATREF, DTDIGIT, DATDEP                 (1 por cupom)
  Confere que a data nova é a data do HRHORA de cada cupom (a emissão que veio da FIKON).
  Caixa: os lançamentos do 103 e do 105 vão para o caixa 4 de 25/11/2026 e o do 143 para o caixa 3 de 14/12/2026 —
  os dois movimentos já estão FECHADOS (SITUACAO 'F'): avisar quem confere o caixa.
  FIS_REGSAIDAS ainda não tem esses cupons. MOV_EXTRATOPROD fica com a data do processamento (como nos outros acertos).

  Segurança: backup em BKP72_MOV_SAIDA, BKP72_MOV_ITSAIDA e BKP72_CXA_LANCTO; transação única; confere a quantidade
  de linhas de cada tabela e só grava se bater; só mexe em linha que ainda está com DTNOTA/DATENT 16/12.
  Como rodar: no SSMS, conectado na PRODUÇÃO, banco dbgemco, executar o script INTEIRO (F5).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @cupons TABLE (NUMNOTA numeric(12,0), SERIE varchar(3), DIAS int, DATA_CERTA date, QTD_SAIDA int, QTD_ITENS int, QTD_CAIXA int);
INSERT INTO @cupons VALUES (103, 'U05', -21, '2026-11-25', 1, 1, 1), (105, 'U05', -21, '2026-11-25', 1, 1, 1), (143, 'U06', -2, '2026-12-14', 1, 3, 1);
DECLARE @CODFIL int = 15, @TPNOTA int = 251, @DATA_ERRADA date = '2026-12-16';
DECLARE @msg varchar(400);

/* 1) Antes */
SELECT c.NUMNOTA, c.SERIE,
       (SELECT COUNT(*) FROM MOV_SAIDA s WHERE s.CODFIL = @CODFIL AND s.TPNOTA = @TPNOTA AND s.NUMNOTA = c.NUMNOTA AND s.SERIE = c.SERIE AND s.DTNOTA = @DATA_ERRADA) AS MOV_SAIDA,
       (SELECT COUNT(*) FROM MOV_ITSAIDA i WHERE i.CODFIL = @CODFIL AND i.TPNOTA = @TPNOTA AND i.NUMNOTA = c.NUMNOTA AND i.SERIE = c.SERIE AND i.DTNOTA = @DATA_ERRADA) AS MOV_ITSAIDA,
       (SELECT COUNT(*) FROM CXA_LANCTO l WHERE l.CODFIL = @CODFIL AND l.TPNOTA = @TPNOTA AND l.NUMNOT = c.NUMNOTA AND l.SERIE = c.SERIE AND l.DATENT = @DATA_ERRADA) AS CXA_LANCTO,
       (SELECT CONVERT(varchar(19), s.HRHORA, 120) FROM MOV_SAIDA s WHERE s.CODFIL = @CODFIL AND s.TPNOTA = @TPNOTA AND s.NUMNOTA = c.NUMNOTA AND s.SERIE = c.SERIE AND s.DTNOTA = @DATA_ERRADA) AS HRHORA,
       CONVERT(varchar(10), c.DATA_CERTA, 103) AS DATA_NOVA
FROM @cupons c;

/* 2) A data nova tem de ser a do HRHORA (emissão da FIKON) e DIAS tem de bater com ela */
IF EXISTS (SELECT 1 FROM @cupons c WHERE DATEADD(day, c.DIAS, @DATA_ERRADA) <> c.DATA_CERTA)
   OR EXISTS (SELECT 1 FROM MOV_SAIDA s JOIN @cupons c ON s.CODFIL = @CODFIL AND s.TPNOTA = @TPNOTA AND s.NUMNOTA = c.NUMNOTA
                                                      AND s.SERIE = c.SERIE AND s.DTNOTA = @DATA_ERRADA
               WHERE CAST(s.HRHORA AS date) <> c.DATA_CERTA)
BEGIN
    RAISERROR('A data nova não bate com o HRHORA (emissão) de algum cupom. Nada foi gravado.', 16, 1);
    RETURN;
END

/* 3) Backup (só na primeira vez) */
IF OBJECT_ID('dbo.BKP72_MOV_SAIDA') IS NULL
    SELECT s.*, GETDATE() AS DT_BKP72 INTO dbo.BKP72_MOV_SAIDA
    FROM MOV_SAIDA s JOIN @cupons c ON s.CODFIL = @CODFIL AND s.TPNOTA = @TPNOTA AND s.NUMNOTA = c.NUMNOTA AND s.SERIE = c.SERIE AND s.DTNOTA = @DATA_ERRADA;
IF OBJECT_ID('dbo.BKP72_MOV_ITSAIDA') IS NULL
    SELECT i.*, GETDATE() AS DT_BKP72 INTO dbo.BKP72_MOV_ITSAIDA
    FROM MOV_ITSAIDA i JOIN @cupons c ON i.CODFIL = @CODFIL AND i.TPNOTA = @TPNOTA AND i.NUMNOTA = c.NUMNOTA AND i.SERIE = c.SERIE AND i.DTNOTA = @DATA_ERRADA;
IF OBJECT_ID('dbo.BKP72_CXA_LANCTO') IS NULL
    SELECT l.*, GETDATE() AS DT_BKP72 INTO dbo.BKP72_CXA_LANCTO
    FROM CXA_LANCTO l JOIN @cupons c ON l.CODFIL = @CODFIL AND l.TPNOTA = @TPNOTA AND l.NUMNOT = c.NUMNOTA AND l.SERIE = c.SERIE AND l.DATENT = @DATA_ERRADA;

/* 4) Acerto */
DECLARE @esperadoSaida int = (SELECT SUM(QTD_SAIDA) FROM @cupons);
DECLARE @esperadoItens int = (SELECT SUM(QTD_ITENS) FROM @cupons);
DECLARE @esperadoCaixa int = (SELECT SUM(QTD_CAIXA) FROM @cupons);
DECLARE @qSaida int, @qItens int, @qCaixa int;

BEGIN TRANSACTION;

UPDATE s SET s.DTNOTA    = DATEADD(day, c.DIAS, s.DTNOTA),
             s.DTEMISSAO = DATEADD(day, c.DIAS, s.DTEMISSAO),
             s.DATENT    = DATEADD(day, c.DIAS, s.DATENT)
FROM MOV_SAIDA s JOIN @cupons c ON s.CODFIL = @CODFIL AND s.TPNOTA = @TPNOTA AND s.NUMNOTA = c.NUMNOTA AND s.SERIE = c.SERIE AND s.DTNOTA = @DATA_ERRADA;
SET @qSaida = @@ROWCOUNT;

UPDATE i SET i.DTNOTA   = DATEADD(day, c.DIAS, i.DTNOTA),
             i.DTATUEST = DATEADD(day, c.DIAS, i.DTATUEST)
FROM MOV_ITSAIDA i JOIN @cupons c ON i.CODFIL = @CODFIL AND i.TPNOTA = @TPNOTA AND i.NUMNOTA = c.NUMNOTA AND i.SERIE = c.SERIE AND i.DTNOTA = @DATA_ERRADA;
SET @qItens = @@ROWCOUNT;

UPDATE l SET l.DATENT  = DATEADD(day, c.DIAS, l.DATENT),
             l.DATREF  = DATEADD(day, c.DIAS, l.DATREF),
             l.DTDIGIT = DATEADD(day, c.DIAS, l.DTDIGIT),
             l.DATDEP  = DATEADD(day, c.DIAS, l.DATDEP)
FROM CXA_LANCTO l JOIN @cupons c ON l.CODFIL = @CODFIL AND l.TPNOTA = @TPNOTA AND l.NUMNOT = c.NUMNOTA AND l.SERIE = c.SERIE AND l.DATENT = @DATA_ERRADA;
SET @qCaixa = @@ROWCOUNT;

IF @qSaida <> @esperadoSaida OR @qItens <> @esperadoItens OR @qCaixa <> @esperadoCaixa
BEGIN
    ROLLBACK TRANSACTION;
    SET @msg = 'Quantidade diferente do esperado (MOV_SAIDA ' + CAST(@qSaida AS varchar(5)) + '/' + CAST(@esperadoSaida AS varchar(5))
        + ', MOV_ITSAIDA ' + CAST(@qItens AS varchar(5)) + '/' + CAST(@esperadoItens AS varchar(5))
        + ', CXA_LANCTO ' + CAST(@qCaixa AS varchar(5)) + '/' + CAST(@esperadoCaixa AS varchar(5)) + '). Nada foi gravado.';
    RAISERROR(@msg, 16, 1);
END
ELSE
BEGIN
    COMMIT TRANSACTION;
    PRINT 'Datas acertadas: MOV_SAIDA ' + CAST(@qSaida AS varchar(5)) + ', MOV_ITSAIDA ' + CAST(@qItens AS varchar(5))
        + ', CXA_LANCTO ' + CAST(@qCaixa AS varchar(5)) + '.';
END

/* 5) Depois */
SELECT s.NUMNOTA, s.SERIE, s.STATUS, CONVERT(varchar(19), s.DTNOTA, 120) DTNOTA, CONVERT(varchar(19), s.HRHORA, 120) HRHORA, s.CHAVENFE
FROM MOV_SAIDA s JOIN @cupons c ON s.CODFIL = @CODFIL AND s.TPNOTA = @TPNOTA AND s.NUMNOTA = c.NUMNOTA AND s.SERIE = c.SERIE
WHERE s.DTNOTA >= '2026-11-20';
SELECT l.NUMNOT, l.SERIE, l.NUMCXA, l.NUMMOV, CONVERT(varchar(10), l.DATENT, 103) DATENT, l.FORMA, l.VALLAN
FROM CXA_LANCTO l JOIN @cupons c ON l.CODFIL = @CODFIL AND l.TPNOTA = @TPNOTA AND l.NUMNOT = c.NUMNOTA AND l.SERIE = c.SERIE
WHERE l.DATENT >= '2026-11-20';
