/*
  67 - Data dos cupons FIKON 4/U06, 25/U06 e 32/U06 (filial 15) para a data real de emissão  -  15/12/2026
  Base: PRODUÇÃO (SQLPROD), banco dbgemco.

  Os três cupons foram reprocessados em 15/12/2026 e entraram com a data do reprocessamento. Na FIKON (fila de
  integração, dataEmissaoOriginal):
    -  4 / U06: emitido em 18/11/2026 e cancelado na FIKON em 18/11 -> chave 23261107201916001392650060000000041093913722
    - 25 / U06: emitido em 10/12/2026                                  -> chave 23261207201916001392650060000000251086462439
    - 32 / U06: emitido em 10/12/2026                                  -> chave 23261207201916001392650060000000321017959863
  Causa: a ApiAcal publicada ainda manda só a hora da emissão e a SP_FIKON_INTEGRA_CUPOM_MOV_SAIDA usa getdate()
  (correção da origem já pronta: ApiAcal no GitHub + script 66, ainda não aplicados em produção).

  O que este script muda (mantendo a hora; só o dia anda para trás: 4 -> -27 dias, 25 e 32 -> -5 dias):
    MOV_SAIDA   : DTNOTA, DTEMISSAO, DATENT, DTATUEST, HRHORA, DTCANCEL (só o 4)   (1 linha por cupom)
    MOV_ITSAIDA : DTNOTA, DTATUEST, HRHORA                                    (4: 1 linha, 25: 3, 32: 11)
    CXA_LANCTO  : DATENT, DATREF, DTDIGIT, DATDEP                             (4: nenhuma, 25: 1, 32: 1)
  FIS_REGSAIDAS ainda não tem esses cupons. MOV_EXTRATOPROD (extrato de estoque) fica com a data do processamento,
  como nas demais integrações; a quantidade em estoque não muda.
  ATENÇÃO: os lançamentos do 25 e do 32 vão para o caixa 3 de 10/12/2026, movimento que já está FECHADO
  (SITUACAO 'F'): avisar quem confere o caixa. O 4 está cancelado e não tem lançamento de caixa.

  Segurança: backup em BKP67_MOV_SAIDA, BKP67_MOV_ITSAIDA e BKP67_CXA_LANCTO; transação única; confere a
  quantidade de linhas de cada tabela e só grava se bater; só mexe em linha que ainda está com DTNOTA/DATENT 15/12.
  Como rodar: no SSMS, conectado na PRODUÇÃO, banco dbgemco, executar o script INTEIRO (F5).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @cupons TABLE (NUMNOTA numeric(12,0), SERIE varchar(3), DIAS int, QTD_SAIDA int, QTD_ITENS int, QTD_CAIXA int);
INSERT INTO @cupons VALUES (4, 'U06', -27, 1, 1, 0), (25, 'U06', -5, 1, 3, 1), (32, 'U06', -5, 1, 11, 1);
DECLARE @CODFIL int = 15, @TPNOTA int = 251, @DATA_ERRADA date = '2026-12-15';

/* 1) Antes */
SELECT c.NUMNOTA, c.SERIE,
       (SELECT COUNT(*) FROM MOV_SAIDA s WHERE s.CODFIL = @CODFIL AND s.TPNOTA = @TPNOTA AND s.NUMNOTA = c.NUMNOTA AND s.SERIE = c.SERIE AND s.DTNOTA = @DATA_ERRADA) AS MOV_SAIDA,
       (SELECT COUNT(*) FROM MOV_ITSAIDA i WHERE i.CODFIL = @CODFIL AND i.TPNOTA = @TPNOTA AND i.NUMNOTA = c.NUMNOTA AND i.SERIE = c.SERIE AND i.DTNOTA = @DATA_ERRADA) AS MOV_ITSAIDA,
       (SELECT COUNT(*) FROM CXA_LANCTO l WHERE l.CODFIL = @CODFIL AND l.TPNOTA = @TPNOTA AND l.NUMNOT = c.NUMNOTA AND l.SERIE = c.SERIE AND l.DATENT = @DATA_ERRADA) AS CXA_LANCTO,
       CONVERT(varchar(10), DATEADD(day, c.DIAS, @DATA_ERRADA), 103) AS DATA_NOVA
FROM @cupons c;

/* 2) Backup (só na primeira vez) */
IF OBJECT_ID('dbo.BKP67_MOV_SAIDA') IS NULL
    SELECT s.*, GETDATE() AS DT_BKP67 INTO dbo.BKP67_MOV_SAIDA
    FROM MOV_SAIDA s JOIN @cupons c ON s.CODFIL = @CODFIL AND s.TPNOTA = @TPNOTA AND s.NUMNOTA = c.NUMNOTA AND s.SERIE = c.SERIE AND s.DTNOTA = @DATA_ERRADA;
IF OBJECT_ID('dbo.BKP67_MOV_ITSAIDA') IS NULL
    SELECT i.*, GETDATE() AS DT_BKP67 INTO dbo.BKP67_MOV_ITSAIDA
    FROM MOV_ITSAIDA i JOIN @cupons c ON i.CODFIL = @CODFIL AND i.TPNOTA = @TPNOTA AND i.NUMNOTA = c.NUMNOTA AND i.SERIE = c.SERIE AND i.DTNOTA = @DATA_ERRADA;
IF OBJECT_ID('dbo.BKP67_CXA_LANCTO') IS NULL
    SELECT l.*, GETDATE() AS DT_BKP67 INTO dbo.BKP67_CXA_LANCTO
    FROM CXA_LANCTO l JOIN @cupons c ON l.CODFIL = @CODFIL AND l.TPNOTA = @TPNOTA AND l.NUMNOT = c.NUMNOTA AND l.SERIE = c.SERIE AND l.DATENT = @DATA_ERRADA;

/* 3) Acerto */
DECLARE @esperadoSaida int = (SELECT SUM(QTD_SAIDA) FROM @cupons);
DECLARE @esperadoItens int = (SELECT SUM(QTD_ITENS) FROM @cupons);
DECLARE @esperadoCaixa int = (SELECT SUM(QTD_CAIXA) FROM @cupons);
DECLARE @qSaida int, @qItens int, @qCaixa int;

BEGIN TRANSACTION;

UPDATE s SET s.DTNOTA    = DATEADD(day, c.DIAS, s.DTNOTA),
             s.DTEMISSAO = DATEADD(day, c.DIAS, s.DTEMISSAO),
             s.DATENT    = DATEADD(day, c.DIAS, s.DATENT),
             s.DTATUEST  = DATEADD(day, c.DIAS, s.DTATUEST),
             s.HRHORA    = DATEADD(day, c.DIAS, s.HRHORA),
             s.DTCANCEL  = CASE WHEN s.DTCANCEL IS NULL THEN NULL ELSE DATEADD(day, c.DIAS, s.DTCANCEL) END
FROM MOV_SAIDA s JOIN @cupons c ON s.CODFIL = @CODFIL AND s.TPNOTA = @TPNOTA AND s.NUMNOTA = c.NUMNOTA AND s.SERIE = c.SERIE AND s.DTNOTA = @DATA_ERRADA;
SET @qSaida = @@ROWCOUNT;

UPDATE i SET i.DTNOTA   = DATEADD(day, c.DIAS, i.DTNOTA),
             i.DTATUEST = DATEADD(day, c.DIAS, i.DTATUEST),
             i.HRHORA   = DATEADD(day, c.DIAS, i.HRHORA)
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
    DECLARE @msg varchar(300) = 'Quantidade diferente do esperado (MOV_SAIDA ' + CAST(@qSaida AS varchar(5)) + '/' + CAST(@esperadoSaida AS varchar(5))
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

/* 4) Depois */
SELECT s.NUMNOTA, s.SERIE, s.STATUS, CONVERT(varchar(19), s.DTNOTA, 120) DTNOTA, CONVERT(varchar(19), s.HRHORA, 120) HRHORA,
       CONVERT(varchar(10), s.DTCANCEL, 103) DTCANCEL, s.CHAVENFE
FROM MOV_SAIDA s JOIN @cupons c ON s.CODFIL = @CODFIL AND s.TPNOTA = @TPNOTA AND s.NUMNOTA = c.NUMNOTA AND s.SERIE = c.SERIE
WHERE s.DTNOTA >= '2026-11-01';
SELECT l.NUMNOT, l.SERIE, l.NUMCXA, l.NUMMOV, CONVERT(varchar(10), l.DATENT, 103) DATENT, l.FORMA, l.VALLAN
FROM CXA_LANCTO l JOIN @cupons c ON l.CODFIL = @CODFIL AND l.TPNOTA = @TPNOTA AND l.NUMNOT = c.NUMNOTA AND l.SERIE = c.SERIE
WHERE l.DATENT >= '2026-11-01';
