/*
  62 - De-para da forma de pagamento FIKON "Crédito de Cliente"  -  11/12/2026
  Base: PRODUÇÃO (SQLPROD), banco dbgemco.

  Erro: venda FIKON paga com "Crédito de Cliente" voltava com
    'Erro SQL 50000: Forma de pagamento FIKON "Crédito de Cliente" (TEF -, 1 parcela(s)) sem de-para em
     dbgemco.dbo.FIKON_DEPARA_PAGAMENTO.'  (ex.: venda 000000066 em 11/12/2026; 000000202 em 09/12/2026).

  Contexto: o crédito de cliente da FIKON nasce de uma devolução feita na FIKON. A integração cria a nota de
  devolução no Gemco, mas não o título de crédito (CRC) que o Gemco usa para controlar o saldo; por isso a venda
  que usa esse crédito não tem título para baixar no Gemco.

  DECISÃO (11/12/2026): gravar no Gemco como DUPLICATA, condição 01 / forma 7.
    - CAD_FORMA 7 / condição 01 existe nas filiais da FIKON (15 e 502), com GERCXA = 'S' e sem geração de título
      (GERCRC vazio): a venda entra no caixa como Duplicata e não gera título a receber.
    - A condição 31 (Duplicata do dia a dia, com título) foi descartada: só existe na filial 15.
  Sem TEF, de 1 a 99 parcelas, sem conveniada (TIPO_CONVENIADA e CODCON_FIXO nulos).

  Pode rodar mais de uma vez: só insere se ainda não houver de-para ativo para "CREDITO DE CLIENTE".
  Depois de rodar: reprocessar na FIKON as vendas que ficaram com falha (fila de integração do PDV).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF NOT EXISTS (SELECT 1 FROM dbgemco.dbo.CAD_FORMA WHERE CONDPGTO = '01' AND FORMA = 7 AND CODFIL = 15)
   OR NOT EXISTS (SELECT 1 FROM dbgemco.dbo.CAD_FORMA WHERE CONDPGTO = '01' AND FORMA = 7 AND CODFIL = 502)
BEGIN
    RAISERROR('Forma 7 / condição 01 não encontrada no CAD_FORMA das filiais 15 e 502. Nada foi gravado.', 16, 1);
    RETURN;
END

IF EXISTS (SELECT 1 FROM dbgemco.dbo.FIKON_DEPARA_PAGAMENTO
           WHERE FORMA_FIKON COLLATE Latin1_General_CI_AI = 'CREDITO DE CLIENTE' COLLATE Latin1_General_CI_AI
             AND ATIVO = 1)
BEGIN
    PRINT 'Já existe de-para ativo para CREDITO DE CLIENTE. Nada foi gravado.';
END
ELSE
BEGIN
    INSERT INTO dbgemco.dbo.FIKON_DEPARA_PAGAMENTO
        (FORMA_FIKON, TEF, PARC_MIN, PARC_MAX, CONDPGTO, FORMA, TIPO_CONVENIADA, CODCON_FIXO, ATIVO, OBS)
    VALUES
        ('CREDITO DE CLIENTE', NULL, 1, 99, '01', 7, NULL, NULL, 1,
         'Credito de cliente (devolucao FIKON) -> 01 / 7 DUPLICATA, sem titulo (script 62)');
    PRINT 'De-para CREDITO DE CLIENTE -> 01 / 7 DUPLICATA gravado.';
END

/* Conferência */
SELECT ID, FORMA_FIKON, TEF, PARC_MIN, PARC_MAX, CONDPGTO, FORMA, TIPO_CONVENIADA, CODCON_FIXO, ATIVO, OBS
FROM dbgemco.dbo.FIKON_DEPARA_PAGAMENTO
WHERE FORMA_FIKON COLLATE Latin1_General_CI_AI = 'CREDITO DE CLIENTE' COLLATE Latin1_General_CI_AI;

SELECT f.CODFIL, f.CONDPGTO, f.FORMA, f.DESCRICAO, f.GERCXA, f.GERCRC
FROM dbgemco.dbo.CAD_FORMA f
WHERE f.CONDPGTO = '01' AND f.FORMA = 7 AND f.CODFIL IN (15, 502);
