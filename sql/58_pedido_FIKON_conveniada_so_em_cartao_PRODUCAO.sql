/*
  58 - Pedido FIKON liberado no caixa: convênio e taxa só nas linhas de cartão  -  10/12/2026
  Base: PRODUÇÃO (SQLPROD), banco dbgemco. Testado antes no DEV (DB-TREINO), com a mesma procedure (mesmo hash).

  Problema (pedido 14400560, filial 15, DUC BCO, 2 parcelas):
    - Quando a FIKON aprova o pedido no caixa, o IntegradorFikon chama a SP_FIKON_ATUALIZA_STATUS_PEDIDO.
      Fora do cartão de crédito ele manda @bandeira vazia e @tipo 'DH' (que vira 'D' no varchar(1)).
    - A proc procurava a conveniada com bandeira vazia, não achava e caía no padrão: CODCON = 1 (isnull(...,1))
      e TAXADM = 2,3 (isnull(...,2.3)). Depois gravava esse convênio e essa taxa em TODAS as linhas do
      CXA_LANCTO do pedido (menos PIX 139), qualquer que fosse a forma.
    - Resultado: DUC BCO, dinheiro, PIX OFF, devolução à vista etc. ficavam com convênio 1 e taxa 2,3, e o
      GEMCONEGINTEGRACRC gerava o título no nome da conveniada 1 (TPCLICRC 2), com lançamento de taxa
      (evento 40), em vez do título do cliente sem taxa (como nos pedidos feitos direto no Gemco).
    - Em pagamento misto (cartão + DUC), a linha do DUC também recebia o convênio do cartão.

  O que muda na procedure:
    1. Sem conveniada achada, @codcon fica NULL (não cai mais no convênio 1).
    2. Caixa, operador, status e movimento continuam em todas as linhas (menos 139), como antes.
    3. Convênio e taxa só nas linhas de cartão do tipo informado: formas da FIKON_DEPARA_PAGAMENTO com
       TIPO_CONVENIADA = @tipo (hoje C: 4 e 26; D: 25 e 43), e só quando a conveniada foi achada.
       O documento do cartão (NUMDOC) vai só para as linhas de cartão, quando veio.
    As demais formas ficam como o pedido foi gravado. Os ramos de PIX (P / F) e de depósito (5 / 145) não mudam.

  Como rodar: no SSMS, conectado na PRODUÇÃO, banco dbgemco, executar o script INTEIRO (F5).
  Para voltar atrás: abrir a cópia SP_FIKON_ATUALIZA_STATUS_PEDIDO_BKP58, trocar o nome pelo original e executar
  como ALTER.
  Os títulos já gerados errados NÃO são corrigidos aqui (ver o fim do script: lista para o financeiro).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_ATUALIZA_STATUS_PEDIDO'));
DECLARE @crlf nchar(2) = NCHAR(13) + NCHAR(10);

DECLARE @deCodcon nvarchar(max) =
    N'SET @codcon = (SELECT isnull(max(TRY_CAST(codcon AS int)),1) FROM dbaplicativos..CASH_CONVENIADAS(nolock) WHERE CAST(BANDEIRA AS varchar(20)) = @bandeira and tipo = @tipo )';
DECLARE @paraCodcon nvarchar(max) =
    N'-- script 58: sem conveniada achada, @codcon fica NULL (antes caia no convenio 1 e gravava em qualquer forma)' + @crlf +
    N'SET @codcon = (SELECT max(TRY_CAST(codcon AS int)) FROM dbaplicativos..CASH_CONVENIADAS(nolock) WHERE CAST(BANDEIRA AS varchar(20)) = @bandeira and tipo = @tipo AND LTRIM(RTRIM(ISNULL(@bandeira, ''''))) <> '''')';

DECLARE @deUpdate nvarchar(max) =
    N'    UPDATE DBGEMCO..CXA_LANCTO SET codfilcxa=@CODFIL, numcxa=@numcxa, nummov=1, codoper=@codoper, status=2, NUMDOC = @documento, TAXADM=@taxadm, CODCON=@codcon WHERE TRY_CAST(numped AS numeric(12,0)) = @NUMPEDVEN and codeve not in (139)';
DECLARE @paraUpdate nvarchar(max) =
    N'    -- script 58: caixa/operador/status em todas as linhas (menos 139). Convenio e taxa so nas linhas de cartao do' + @crlf +
    N'    -- tipo (formas da FIKON_DEPARA_PAGAMENTO com TIPO_CONVENIADA = @tipo) e so com conveniada achada. DUC,' + @crlf +
    N'    -- dinheiro, deposito etc. ficam como o pedido foi gravado. NUMDOC (documento do cartao) so nas linhas de cartao.' + @crlf +
    N'    UPDATE DBGEMCO..CXA_LANCTO SET codfilcxa=@CODFIL, numcxa=@numcxa, nummov=1, codoper=@codoper, status=2 WHERE TRY_CAST(numped AS numeric(12,0)) = @NUMPEDVEN and codeve not in (139)' + @crlf +
    N'    IF LTRIM(RTRIM(ISNULL(@documento, ''''))) <> ''''' + @crlf +
    N'        UPDATE l SET NUMDOC = @documento FROM DBGEMCO..CXA_LANCTO l WHERE TRY_CAST(l.numped AS numeric(12,0)) = @NUMPEDVEN and l.codeve not in (139) AND l.FORMA IN (SELECT d.FORMA FROM dbgemco.dbo.FIKON_DEPARA_PAGAMENTO d WHERE d.ATIVO = 1 AND d.TIPO_CONVENIADA IS NOT NULL)' + @crlf +
    N'    IF @codcon IS NOT NULL' + @crlf +
    N'        UPDATE l SET TAXADM=@taxadm, CODCON=@codcon FROM DBGEMCO..CXA_LANCTO l WHERE TRY_CAST(l.numped AS numeric(12,0)) = @NUMPEDVEN and l.codeve not in (139) AND l.FORMA IN (SELECT d.FORMA FROM dbgemco.dbo.FIKON_DEPARA_PAGAMENTO d WHERE d.ATIVO = 1 AND d.TIPO_CONVENIADA = @tipo)';

IF CHARINDEX(N'script 58', ISNULL(@def, N'')) > 0
BEGIN
    PRINT 'SP_FIKON_ATUALIZA_STATUS_PEDIDO ja esta na versao do script 58. Nada a fazer.';
END
ELSE IF @def IS NULL
     OR HASHBYTES('SHA2_256', @def) <> 0x0D564435AB1F40D9161B54EECE28EA8580C76D37F555CF86BFF7D5C7155E075A
     OR (LEN(@def) - LEN(REPLACE(@def, @deCodcon, N''))) / LEN(@deCodcon) <> 1
     OR (LEN(@def) - LEN(REPLACE(@def, @deUpdate, N''))) / LEN(@deUpdate) <> 1
BEGIN
    RAISERROR('Nada foi alterado: SP_FIKON_ATUALIZA_STATUS_PEDIDO esta numa versao diferente da esperada.', 16, 1);
END
ELSE
BEGIN
    DECLARE @sql nvarchar(max);

    IF OBJECT_ID('dbo.SP_FIKON_ATUALIZA_STATUS_PEDIDO_BKP58') IS NULL
    BEGIN
        SET @sql = REPLACE(@def, N'[dbo].[SP_FIKON_ATUALIZA_STATUS_PEDIDO]', N'[dbo].[SP_FIKON_ATUALIZA_STATUS_PEDIDO_BKP58]');
        EXEC sys.sp_executesql @sql;
    END

    IF OBJECT_ID('dbo.SP_FIKON_ATUALIZA_STATUS_PEDIDO_BKP58') IS NULL
    BEGIN
        RAISERROR('Nao foi possivel guardar a copia SP_FIKON_ATUALIZA_STATUS_PEDIDO_BKP58. Nada foi alterado.', 16, 1);
    END
    ELSE
    BEGIN
        SET @sql = REPLACE(@def, @deCodcon, @paraCodcon);
        SET @sql = REPLACE(@sql, @deUpdate, @paraUpdate);
        SET @sql = STUFF(@sql, CHARINDEX(N'CREATE PROC', @sql), LEN(N'CREATE PROC'), N'ALTER PROC');
        EXEC sys.sp_executesql @sql;
        PRINT 'SP_FIKON_ATUALIZA_STATUS_PEDIDO alterada (script 58). Copia: SP_FIKON_ATUALIZA_STATUS_PEDIDO_BKP58.';
    END
END
GO

/* Conferência: a versão nova precisa ter os dois trechos do script 58. */
SELECT CASE WHEN CHARINDEX(N'script 58: sem conveniada', OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_ATUALIZA_STATUS_PEDIDO'))) > 0
             AND CHARINDEX(N'script 58: caixa/operador', OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_ATUALIZA_STATUS_PEDIDO'))) > 0
            THEN 'OK - procedure na versao do script 58' ELSE 'ATENCAO - procedure NAO alterada' END AS RESULTADO;
GO

/* Títulos abertos no nome da conveniada que nasceram de pedido FIKON em forma que não é cartão
   (para o financeiro acertar: título do cliente, sem taxa). Só leitura. */
SELECT t.CODFIL, t.NUMTIT, t.DESDTIT, t.NUMPED, t.CODCLI, t.TPCLICRC, t.CODCLICRC, t.CODPORT, t.VLORIG, t.SLDTIT, t.TAXADM,
       CONVERT(varchar(10), t.DTEMISSAO, 103) AS EMISSAO
FROM CRC_TITULO t
JOIN (SELECT DISTINCT pedido_gemco FROM FIKON_INTEGRACAO_PEDIDO) i ON i.pedido_gemco = t.NUMPED
WHERE t.STATUS = 1
  AND t.TPCLICRC = '2'
  AND NOT EXISTS (SELECT 1 FROM CXA_LANCTO l
                  WHERE TRY_CAST(l.NUMPED AS numeric(12,0)) = t.NUMPED
                    AND l.FORMA IN (SELECT d.FORMA FROM FIKON_DEPARA_PAGAMENTO d WHERE d.TIPO_CONVENIADA IS NOT NULL))
ORDER BY t.DTEMISSAO, t.CODFIL, t.NUMTIT, t.DESDTIT;
