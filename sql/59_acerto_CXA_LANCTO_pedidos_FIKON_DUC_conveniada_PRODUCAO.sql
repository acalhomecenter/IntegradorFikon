/*
  59 - Acerto do CXA_LANCTO dos pedidos FIKON em DUC BCO que ficaram com convênio 1 e taxa 2,3  -  10/12/2026
  Base: PRODUÇÃO (SQLPROD), banco dbgemco. Rodar DEPOIS do script 58 (que impede novos casos).

  Os 7 pedidos abaixo foram liberados pela integração com a SP_FIKON_ATUALIZA_STATUS_PEDIDO antiga, que gravou
  convênio 1 (Mastercard crédito) e taxa 2,3 nas parcelas de DUC BCO (forma 15). No Gemco, pedido em DUC BCO fica
  sem convênio e com taxa 0. São 14 parcelas, conferidas em 10/12/2026.
  Os títulos (CRC_TITULO) desses pedidos o FINANCEIRO acerta pelo Gemco (cancela o da conveniada e gera o do
  cliente, sem taxa). Este script mexe só no CXA_LANCTO.

  O que faz: guarda as linhas em BKP59_CXA_LANCTO e grava CODCON = NULL e TAXADM = 0 só nas parcelas que ainda
  estão em DUC BCO com convênio 1 e taxa 2,3. Pode rodar mais de uma vez (a segunda não acha nada).
  O gatilho CXA_LANCTO_TR_UPD só recalcula o FLVALIDAPAFECF; não mexe em título nem em valor.

  Como rodar: no SSMS, conectado na PRODUÇÃO, banco dbgemco, executar o script INTEIRO (F5).
  Para voltar atrás: UPDATE com os valores de BKP59_CXA_LANCTO pela mesma chave (CODFIL, NUMPED, NUMPRC, NUMLAN, DATREF).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @pedidos TABLE (NUMPED numeric(12, 0) PRIMARY KEY);
INSERT INTO @pedidos (NUMPED) VALUES (14400560), (14400239), (14377723), (14292611), (14272388), (14196844), (14117708);

DECLARE @FORMA_DUC int = 15;          -- DUC BCO
DECLARE @CODCON_ERRADO int = 1;       -- caiu no padrão isnull(..., 1) da proc antiga
DECLARE @TAXA_ERRADA numeric(10, 4) = 2.3;

/* 1) Antes: parcelas que vão ser acertadas (esperado: 14) */
SELECT l.CODFIL, l.NUMPED, l.NUMPRC, l.NUMLAN, l.FORMA, l.CODEVE, l.CODCON, l.TAXADM, l.VALLAN, l.STATUS,
       CONVERT(varchar(10), l.DATENT, 103) AS DATENT
FROM CXA_LANCTO l
JOIN @pedidos p ON p.NUMPED = l.NUMPED
WHERE l.FORMA = @FORMA_DUC AND l.CODCON = @CODCON_ERRADO AND l.TAXADM = @TAXA_ERRADA
ORDER BY l.NUMPED, l.NUMPRC;

/* 2) Backup (só na primeira vez) */
IF OBJECT_ID('dbo.BKP59_CXA_LANCTO') IS NULL
    SELECT l.*, GETDATE() AS DT_BKP59
      INTO dbo.BKP59_CXA_LANCTO
      FROM CXA_LANCTO l
      JOIN @pedidos p ON p.NUMPED = l.NUMPED;

/* 3) Acerto */
BEGIN TRANSACTION;

UPDATE l
   SET l.CODCON = NULL,
       l.TAXADM = 0
  FROM CXA_LANCTO l
  JOIN @pedidos p ON p.NUMPED = l.NUMPED
 WHERE l.FORMA = @FORMA_DUC
   AND l.CODCON = @CODCON_ERRADO
   AND l.TAXADM = @TAXA_ERRADA;

DECLARE @acertadas int = @@ROWCOUNT;
PRINT 'Parcelas acertadas (CODCON NULL, TAXADM 0): ' + CAST(@acertadas AS varchar(10));

IF @acertadas > 14
BEGIN
    ROLLBACK TRANSACTION;
    RAISERROR('Mais parcelas do que o esperado (14). Nada foi gravado.', 16, 1);
END
ELSE
    COMMIT TRANSACTION;

/* 4) Depois: todas as parcelas dos 7 pedidos (esperado: forma 15, CODCON NULL, TAXADM 0) */
SELECT l.CODFIL, l.NUMPED, l.NUMPRC, l.FORMA, l.CODCON, l.TAXADM, l.VALLAN, l.STATUS
FROM CXA_LANCTO l
JOIN @pedidos p ON p.NUMPED = l.NUMPED
ORDER BY l.NUMPED, l.NUMPRC;
