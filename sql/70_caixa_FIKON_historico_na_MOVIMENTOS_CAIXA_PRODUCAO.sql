/*
  70 - Caixa FIKON: copiar para a MOVIMENTOS_CAIXA os movimentos já abertos só na CXA_MOVIMENTO  -  15/12/2026
  Base: PRODUÇÃO (SQLPROD), banco dbgemco.

  Até o script 69 (15/12/2026 14:45) a integração FIKON e o job 17 abriam o movimento do caixa direto na
  CXA_MOVIMENTO. Esses movimentos não existem na MOVIMENTOS_CAIXA (a tabela do PDV do Gemco).
  Levantamento de 15/12: 23 movimentos dos caixas da FIKON (FIKON_CAD_CAIXA) — filial 15 (DM), caixas 3 e 4,
  de 18/11 a 15/12 (20), e filial 19, caixas 1 e 2, de 14/12 e 15/12 (3).

  O que faz: insere na MOVIMENTOS_CAIXA uma linha igual a cada um desses movimentos (filial, caixa, movimento,
  operador, data, situação, datas/horas, notas, saldo inicial e status). Não mexe na CXA_MOVIMENTO.
  O gatilho MOVIMENTOS_CAIXA_TR_INS criaria a CXA_MOVIMENTO de novo (chave duplicada): por isso ele é desligado só
  durante o INSERT, dentro da transação, e religado logo depois. Enquanto isso a MOVIMENTOS_CAIXA fica travada
  (milissegundos): RODAR FORA DO HORÁRIO DAS LOJAS, com os PDVs parados.

  Segurança: transação única; confere que são exatamente @ESPERADO movimentos e que a CXA_MOVIMENTO não mudou de
  quantidade; só grava se bater. Guarda a lista do que foi inserido em BKP70_MOVIMENTOS_CAIXA (para desfazer:
  apagar da MOVIMENTOS_CAIXA as linhas dessa lista).
  Como rodar: no SSMS, conectado na PRODUÇÃO como sysadmin (sa), banco dbgemco, executar o script INTEIRO (F5).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @ESPERADO int = 23;

/* 1) Movimentos dos caixas da FIKON que estão só na CXA_MOVIMENTO */
IF OBJECT_ID('tempdb..#mov') IS NOT NULL DROP TABLE #mov;
SELECT m.CODFIL, m.NUMCXA, m.NUMMOV, m.CODOPER, m.DATAINI, m.SITUACAO, m.DATAFIM, m.HORAINI, m.HORAFIM, m.DATAPR,
       m.NR_NF_INI, m.NR_NF_FIM, m.SALDOINI, m.STATUS, m.FLIMPDAV
  INTO #mov
  FROM dbo.CXA_MOVIMENTO m
 WHERE EXISTS (SELECT 1 FROM dbo.FIKON_CAD_CAIXA c
                WHERE c.CODFIL = m.CODFIL AND c.CAIXA = m.NUMCXA AND c.CODOPER = m.CODOPER)
   AND NOT EXISTS (SELECT 1 FROM dbo.MOVIMENTOS_CAIXA x
                    WHERE x.FILIAL = m.CODFIL AND x.NUMCXA = m.NUMCXA AND x.NUMMOV = m.NUMMOV
                      AND x.CODOPER = m.CODOPER AND x.DATAINI = m.DATAINI);

SELECT CODFIL, NUMCXA, NUMMOV, CODOPER, CONVERT(varchar(10), DATAINI, 103) AS DATAINI, SITUACAO, SALDOINI
  FROM #mov ORDER BY CODFIL, DATAINI, NUMCXA;

/* 2) Cópia */
DECLARE @qtd int = (SELECT COUNT(*) FROM #mov);
DECLARE @cxaAntes int = (SELECT COUNT(*) FROM dbo.CXA_MOVIMENTO);
DECLARE @inseridos int, @cxaDepois int, @msg varchar(300);

IF @qtd <> @ESPERADO
BEGIN
    SET @msg = 'Esperava ' + CAST(@ESPERADO AS varchar(5)) + ' movimentos, achou ' + CAST(@qtd AS varchar(5)) +
               '. Nada foi gravado (confira a lista acima).';
    RAISERROR(@msg, 16, 1);
END
ELSE
BEGIN
    BEGIN TRANSACTION t70;

    DISABLE TRIGGER dbo.MOVIMENTOS_CAIXA_TR_INS ON dbo.MOVIMENTOS_CAIXA;

    INSERT INTO dbo.MOVIMENTOS_CAIXA
        (NUMCXA, NUMMOV, CODOPER, DATAINI, SITUACAO, DATAFIM, HORAINI, HORAFIM, DATAPR, NR_NF_INI, NR_NF_FIM,
         SALDOINI, STATUS, CODFIL, FLREPLICA, FLINT, FILIAL, FLIMPDAV)
    SELECT NUMCXA, NUMMOV, CODOPER, DATAINI, SITUACAO, DATAFIM, HORAINI, HORAFIM, DATAPR, ISNULL(NR_NF_INI, 0), ISNULL(NR_NF_FIM, 0),
           ISNULL(SALDOINI, 0), STATUS, NULL, NULL, NULL, CODFIL, ISNULL(FLIMPDAV, 'N')
      FROM #mov;
    SET @inseridos = @@ROWCOUNT;

    ENABLE TRIGGER dbo.MOVIMENTOS_CAIXA_TR_INS ON dbo.MOVIMENTOS_CAIXA;

    SET @cxaDepois = (SELECT COUNT(*) FROM dbo.CXA_MOVIMENTO);

    IF @inseridos <> @ESPERADO OR @cxaDepois <> @cxaAntes
    BEGIN
        ROLLBACK TRANSACTION t70;
        SET @msg = 'Inseridos ' + CAST(@inseridos AS varchar(5)) + ' de ' + CAST(@ESPERADO AS varchar(5)) +
                   '; CXA_MOVIMENTO ' + CAST(@cxaAntes AS varchar(10)) + ' -> ' + CAST(@cxaDepois AS varchar(10)) + '. Nada foi gravado.';
        RAISERROR(@msg, 16, 1);
    END
    ELSE
    BEGIN
        IF OBJECT_ID('dbo.BKP70_MOVIMENTOS_CAIXA') IS NULL
            SELECT CODFIL AS FILIAL, NUMCXA, NUMMOV, CODOPER, DATAINI, GETDATE() AS DT_BKP70
              INTO dbo.BKP70_MOVIMENTOS_CAIXA FROM #mov;
        COMMIT TRANSACTION t70;
        PRINT 'Copiados ' + CAST(@inseridos AS varchar(5)) + ' movimentos para a MOVIMENTOS_CAIXA.';
    END
END

/* 3) Conferência */
SELECT (SELECT is_disabled FROM sys.triggers WHERE name = 'MOVIMENTOS_CAIXA_TR_INS') AS GATILHO_DESLIGADO;  -- deve ser 0
SELECT CAST(x.FILIAL AS varchar(5)) AS FILIAL, x.NUMCXA, x.NUMMOV, x.CODOPER, CONVERT(varchar(10), x.DATAINI, 103) AS DATAINI,
       x.SITUACAO, x.SALDOINI, m.SALDOINI AS SALDOINI_CXA_MOVIMENTO
  FROM dbo.MOVIMENTOS_CAIXA x
  JOIN dbo.CXA_MOVIMENTO m ON m.CODFIL = x.FILIAL AND m.NUMCXA = x.NUMCXA AND m.NUMMOV = x.NUMMOV
                          AND m.CODOPER = x.CODOPER AND m.DATAINI = x.DATAINI
 WHERE EXISTS (SELECT 1 FROM dbo.FIKON_CAD_CAIXA c WHERE c.CODFIL = x.FILIAL AND c.CAIXA = x.NUMCXA AND c.CODOPER = x.CODOPER)
 ORDER BY x.FILIAL, x.DATAINI, x.NUMCXA;
