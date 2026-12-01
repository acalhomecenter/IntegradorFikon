/* =====================================================================================================
   Script 44 (26/11/2026) - Integração do caixa FIKON -> Gemco: estrutura, parâmetros, sangria e fundo de troco
   Projeto: C:\IntegradorFikon\docs\projeto_integracao_caixa_FIKON_Gemco.md

   Vale para TODAS as lojas da ACAL: nada de loja, caixa, operador, evento ou forma fica fixo nas procs.
     - filial      : FIKON_VINCULO_FILIAL (estabelecimento FIKON -> filial Gemco);
     - caixa/oper. : FIKON_CAD_CAIXA (o de-para série -> caixa/operador que o cupom já usa), com o código do caixa
                     da FIKON nas colunas novas CODIGO_FIKON / CAIXA_FIKON (preenchidas pelo script 46);
     - eventos/forma/status/série: FIKON_CAIXA_PARAMETRO (CODFIL 0 = padrão de todas as filiais; uma linha com
       o CODFIL da loja sobrepõe o padrão só para ela).

   Cria:
     1. FIKON_CAIXA_PARAMETRO        - parâmetros do Gemco usados pela integração de caixa. O padrão (CODFIL 0) é
                                       preenchido a partir do próprio cadastro CXA_EVENTO (RESEVE + FLTPEVENTO).
     2. FIKON_CAD_CAIXA (ALTER)      - colunas CODIGO_FIKON e CAIXA_FIKON: qual caixa da FIKON emite cada série.
     3. FIKON_INTEGRACAO_CAIXA       - controle: cada operação da FIKON (CHCRIACAO + evento) entra uma vez só.
     4. SP_FIKON_CAIXA_CONTEXTO      - resolve filial, caixa, operador e parâmetros (usada pelas procs de caixa).
     5. SP_FIKON_CAIXA_MOVIMENTO_DIA - acha (ou abre) o movimento do caixa no dia; roda dentro da transação de quem chama.
     6. SP_FIKON_CAIXA_SANGRIA       - grava a sangria na CXA_SANGRIA como o PDV.
     7. SP_FIKON_CAIXA_FUNDO_TROCO   - soma o fundo de troco no SALDOINI do movimento do dia.

   Reenvio do mesmo evento não grava de novo ('JA_INTEGRADO'). Erros de cadastro sobem como erro
   (THROW 50101-50105, 50111) e a FIKON reenvia depois de corrigido. Pode rodar de novo (IF NOT EXISTS / CREATE OR ALTER).
   O código do caixa FIKON de cada série fica no script 46 (dados), fora daqui.
   ===================================================================================================== */

USE [dbgemco]
GO

/* ------------------------------- 1. Parâmetros ---------------------------------------------------- */
IF OBJECT_ID('dbo.FIKON_CAIXA_PARAMETRO') IS NULL
BEGIN
    CREATE TABLE dbo.FIKON_CAIXA_PARAMETRO (
        CODFIL            int          NOT NULL CONSTRAINT PK_FIKON_CAIXA_PARAMETRO PRIMARY KEY, -- 0 = padrão
        CODEVE_SANGRIA    numeric(6,0) NOT NULL,  -- evento da sangria (CXA_SANGRIA)
        CODEVE_SOBRA      numeric(6,0) NOT NULL,  -- evento da sobra de caixa (CXA_LANCTO)
        CODEVE_QUEBRA     numeric(6,0) NOT NULL,  -- evento da quebra/falta de caixa (CXA_SANGRIA)
        FORMA_DINHEIRO    numeric(6,0) NOT NULL,  -- forma dinheiro
        STATUS_LANCAMENTO numeric(1,0) NOT NULL,  -- STATUS gravado nos lançamentos
        TIPOPED_SOBRA     numeric(1,0) NOT NULL,  -- TIPOPED da sobra (lançamento sem pedido)
        SERIE_SOBRA       varchar(3)   NOT NULL,  -- SERIE da sobra (lançamento sem nota)
        DTALTERACAO       datetime     NOT NULL CONSTRAINT DF_FIKON_CAIXA_PARAMETRO_DT DEFAULT (GETDATE())
    );
END
GO

-- Padrão (CODFIL 0) tirado do cadastro de eventos do Gemco: evento de movimento (FLTPEVENTO 'M') e forma ('F').
-- STATUS / TIPOPED / SERIE seguem o lançamento da conferência de caixa do GemcoCaixa (STATUS 2, TIPOPED 6, SERIE 'X').
IF NOT EXISTS (SELECT 1 FROM dbo.FIKON_CAIXA_PARAMETRO WHERE CODFIL = 0)
BEGIN
    DECLARE @san numeric(6,0), @sob numeric(6,0), @qbr numeric(6,0), @din numeric(6,0), @qt int;

    SELECT @qt = COUNT(*), @san = MAX(CODEVE) FROM dbo.CXA_EVENTO WHERE RESEVE = 'SANGRIA'  AND FLTPEVENTO = 'M';
    IF @qt <> 1 THROW 50100, 'FIKON_CAIXA_PARAMETRO: evento de SANGRIA não encontrado (ou repetido) na CXA_EVENTO. Preencha o padrão manualmente.', 1;
    SELECT @qt = COUNT(*), @sob = MAX(CODEVE) FROM dbo.CXA_EVENTO WHERE RESEVE = 'SOBRA'    AND FLTPEVENTO = 'M';
    IF @qt <> 1 THROW 50100, 'FIKON_CAIXA_PARAMETRO: evento de SOBRA não encontrado (ou repetido) na CXA_EVENTO. Preencha o padrão manualmente.', 1;
    SELECT @qt = COUNT(*), @qbr = MAX(CODEVE) FROM dbo.CXA_EVENTO WHERE RESEVE = 'QUEBRA'   AND FLTPEVENTO = 'M';
    IF @qt <> 1 THROW 50100, 'FIKON_CAIXA_PARAMETRO: evento de QUEBRA não encontrado (ou repetido) na CXA_EVENTO. Preencha o padrão manualmente.', 1;
    SELECT @qt = COUNT(*), @din = MAX(CODEVE) FROM dbo.CXA_EVENTO WHERE RESEVE = 'DINHEIRO' AND FLTPEVENTO = 'F';
    IF @qt <> 1 THROW 50100, 'FIKON_CAIXA_PARAMETRO: forma DINHEIRO não encontrada (ou repetida) na CXA_EVENTO. Preencha o padrão manualmente.', 1;

    INSERT INTO dbo.FIKON_CAIXA_PARAMETRO
        (CODFIL, CODEVE_SANGRIA, CODEVE_SOBRA, CODEVE_QUEBRA, FORMA_DINHEIRO, STATUS_LANCAMENTO, TIPOPED_SOBRA, SERIE_SOBRA)
    VALUES (0, @san, @sob, @qbr, @din, 2, 6, 'X');
END
GO

/* ------------------------------- 2. De-para do caixa: a FIKON_CAD_CAIXA de sempre ----------------- */
-- A FIKON_CAD_CAIXA (CODFIL, SERIE, CAIXA, CODOPER) já é o de-para da série NFC-e para o caixa/operador do Gemco,
-- usado pelo cupom (SP_FIKON_NOTA_GRAVAR_FINANCEIRO), pelo pedido (SP_FIKON_ATUALIZA_STATUS_PEDIDO) e pelo job 17.
-- Ganha duas colunas opcionais para dizer qual caixa da FIKON emite aquela série. Quem já usa a tabela lista as
-- colunas pelo nome, então nada muda para eles.
IF COL_LENGTH('dbo.FIKON_CAD_CAIXA', 'CODIGO_FIKON') IS NULL
    ALTER TABLE dbo.FIKON_CAD_CAIXA ADD CODIGO_FIKON varchar(30) NULL;   -- código do caixa (disponível) na FIKON
GO
IF COL_LENGTH('dbo.FIKON_CAD_CAIXA', 'CAIXA_FIKON') IS NULL
    ALTER TABLE dbo.FIKON_CAD_CAIXA ADD CAIXA_FIKON numeric(15,0) NULL;  -- chave do disponível na FIKON (opcional)
GO

/* ------------------------------- 3. Controle ------------------------------------------------------ */
IF OBJECT_ID('dbo.FIKON_INTEGRACAO_CAIXA') IS NULL
BEGIN
    CREATE TABLE dbo.FIKON_INTEGRACAO_CAIXA (
        ID              int IDENTITY(1,1) NOT NULL CONSTRAINT PK_FIKON_INTEGRACAO_CAIXA PRIMARY KEY,
        CHCRIACAO_FIKON numeric(15,0) NOT NULL,
        EVENTO          varchar(30)   NOT NULL,
        CODFIL          int           NOT NULL,
        NUMCXA          numeric(3,0)  NOT NULL,
        CODOPER         numeric(4,0)  NOT NULL,
        NUMMOV          numeric(2,0)  NOT NULL,
        DATA            datetime      NOT NULL,
        NUMPRC          numeric(3,0)  NULL,
        NUMLAN          numeric(4,0)  NULL,
        VALOR           numeric(15,2) NOT NULL,
        OPERADOR_FIKON  varchar(100)  NULL,
        DTINCLUSAO      datetime      NOT NULL CONSTRAINT DF_FIKON_INTEGRACAO_CAIXA_DT DEFAULT (GETDATE())
    );
    CREATE UNIQUE INDEX UX_FIKON_INTEGRACAO_CAIXA ON dbo.FIKON_INTEGRACAO_CAIXA (CHCRIACAO_FIKON, EVENTO);
END
GO

/* ------------------------------- 4. Contexto (filial, caixa, operador, parâmetros) ---------------- */
CREATE OR ALTER PROCEDURE dbo.SP_FIKON_CAIXA_CONTEXTO
    @operacao           varchar(40),            -- texto da operação, só para a mensagem de erro
    @estabelecimento    int,
    @caixa_fikon        numeric(15,0) = NULL,
    @codigo_caixa_fikon varchar(30)   = NULL,
    @codfil             int           OUTPUT,
    @numcxa             numeric(3,0)  OUTPUT,
    @codoper            numeric(4,0)  OUTPUT,
    @codeve_sangria     numeric(6,0)  OUTPUT,
    @codeve_sobra       numeric(6,0)  OUTPUT,
    @codeve_quebra      numeric(6,0)  OUTPUT,
    @forma_dinheiro     numeric(6,0)  OUTPUT,
    @status_lancamento  numeric(1,0)  OUTPUT,
    @tipoped_sobra      numeric(1,0)  OUTPUT,
    @serie_sobra        varchar(3)    OUTPUT
AS
-- Script 44: resolve, para qualquer loja, a filial (FIKON_VINCULO_FILIAL), o caixa/operador (FIKON_CAD_CAIXA)
-- e os parâmetros do Gemco (FIKON_CAIXA_PARAMETRO: linha da filial, senão o padrão CODFIL 0).
BEGIN
    SET NOCOUNT ON;
    DECLARE @msg varchar(400);

    SELECT @codfil = NULL, @numcxa = NULL, @codoper = NULL, @codeve_sangria = NULL;

    SELECT TOP (1) @codfil = v.filial_genco FROM dbo.FIKON_VINCULO_FILIAL v WHERE v.filial_fikon = @estabelecimento;
    IF @codfil IS NULL
    BEGIN
        SET @msg = @operacao + ' FIKON: estabelecimento ' + CONVERT(varchar(15), @estabelecimento) + ' sem vínculo em FIKON_VINCULO_FILIAL.';
        THROW 50102, @msg, 1;
    END

    -- de-para pela FIKON_CAD_CAIXA: a chave do disponível tem preferência sobre o código.
    -- Um caixa da FIKON pode ter mais de uma série; todas precisam apontar para o mesmo caixa/operador do Gemco.
    DECLARE @dp TABLE (CAIXA int, CODOPER int, PELACHAVE bit);
    INSERT INTO @dp (CAIXA, CODOPER, PELACHAVE)
    SELECT c.CAIXA, c.CODOPER, CASE WHEN @caixa_fikon IS NOT NULL AND c.CAIXA_FIKON = @caixa_fikon THEN 1 ELSE 0 END
      FROM dbo.FIKON_CAD_CAIXA c
     WHERE c.CODFIL = @codfil AND c.CAIXA IS NOT NULL AND c.CODOPER IS NOT NULL
       AND ((@caixa_fikon IS NOT NULL AND c.CAIXA_FIKON = @caixa_fikon)
         OR (@codigo_caixa_fikon IS NOT NULL AND UPPER(LTRIM(RTRIM(c.CODIGO_FIKON))) = UPPER(LTRIM(RTRIM(@codigo_caixa_fikon)))));
    IF EXISTS (SELECT 1 FROM @dp WHERE PELACHAVE = 1)
        DELETE FROM @dp WHERE PELACHAVE = 0;

    IF NOT EXISTS (SELECT 1 FROM @dp)
    BEGIN
        SET @msg = @operacao + ' FIKON: caixa ' + ISNULL(@codigo_caixa_fikon, '') + ' (' + ISNULL(CONVERT(varchar(15), @caixa_fikon), '-') +
                   ') da filial ' + CONVERT(varchar(5), @codfil) + ' sem de-para em FIKON_CAD_CAIXA (CODIGO_FIKON / CAIXA_FIKON).';
        THROW 50103, @msg, 1;
    END
    IF (SELECT COUNT(*) FROM (SELECT DISTINCT CAIXA, CODOPER FROM @dp) x) > 1
    BEGIN
        SET @msg = @operacao + ' FIKON: caixa ' + ISNULL(@codigo_caixa_fikon, '') + ' da filial ' + CONVERT(varchar(5), @codfil) +
                   ' aponta para mais de um caixa/operador na FIKON_CAD_CAIXA.';
        THROW 50105, @msg, 1;
    END
    SELECT TOP (1) @numcxa = CAIXA, @codoper = CODOPER FROM @dp;

    SELECT TOP (1) @codeve_sangria = p.CODEVE_SANGRIA, @codeve_sobra = p.CODEVE_SOBRA, @codeve_quebra = p.CODEVE_QUEBRA,
                   @forma_dinheiro = p.FORMA_DINHEIRO, @status_lancamento = p.STATUS_LANCAMENTO,
                   @tipoped_sobra = p.TIPOPED_SOBRA, @serie_sobra = p.SERIE_SOBRA
      FROM dbo.FIKON_CAIXA_PARAMETRO p
     WHERE p.CODFIL IN (@codfil, 0)
     ORDER BY CASE WHEN p.CODFIL = @codfil THEN 0 ELSE 1 END;
    IF @codeve_sangria IS NULL
    BEGIN
        SET @msg = @operacao + ' FIKON: sem parâmetros em FIKON_CAIXA_PARAMETRO para a filial ' + CONVERT(varchar(5), @codfil) + ' nem padrão (CODFIL 0).';
        THROW 50104, @msg, 1;
    END
END
GO

/* ------------------------------- 5. Movimento do caixa no dia ------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.SP_FIKON_CAIXA_MOVIMENTO_DIA
    @codfil   int,
    @numcxa   numeric(3,0),
    @codoper  numeric(4,0),
    @data     datetime,
    @saldoini numeric(15,2) = 0,   -- usado só quando o movimento é aberto aqui
    @nummov   numeric(2,0)  OUTPUT,
    @abriu    bit           OUTPUT
AS
-- Script 44: movimento do caixa no dia (o aberto primeiro). Sem movimento, abre o primeiro (SITUACAO 'I'), como o job 17.
-- Deve ser chamada dentro da transação de quem chama (os locks ficam até o COMMIT dela).
BEGIN
    SET NOCOUNT ON;
    SELECT @nummov = NULL, @abriu = 0;

    SELECT TOP (1) @nummov = m.NUMMOV
      FROM dbo.CXA_MOVIMENTO m WITH (UPDLOCK, HOLDLOCK)
     WHERE m.CODFIL = @codfil AND m.NUMCXA = @numcxa AND m.CODOPER = @codoper AND m.DATAINI = @data
     ORDER BY CASE WHEN m.SITUACAO = 'I' THEN 0 ELSE 1 END, m.NUMMOV DESC;

    IF @nummov IS NULL
    BEGIN
        SELECT @nummov = ISNULL(MAX(m.NUMMOV), 0) + 1
          FROM dbo.CXA_MOVIMENTO m WITH (UPDLOCK, HOLDLOCK)
         WHERE m.CODFIL = @codfil AND m.NUMCXA = @numcxa AND m.DATAINI = @data;

        INSERT INTO dbo.CXA_MOVIMENTO
            (CODFIL, NUMCXA, NUMMOV, CODOPER, DATAINI, SITUACAO, DATAFIM, HORAINI, HORAFIM, DATAPR,
             NR_NF_INI, NR_NF_FIM, NR_NF_ATUAL, NR_REEMISS_PV, NR_REEMISS_NF, SALDOINI, STATUS, FLREPLICA,
             FLINT, FLRECONC, CODOPEGER, OBS, CODREP, FLAUDITADO, FLIMPDAV)
        VALUES (@codfil, @numcxa, @nummov, @codoper, @data, 'I', NULL, NULL, NULL, NULL,
             0, 0, NULL, NULL, NULL, ISNULL(@saldoini, 0), NULL, NULL,
             NULL, NULL, NULL, NULL, NULL, 'N', NULL);
        SET @abriu = 1;
    END
END
GO

/* ------------------------------- 6. Sangria ------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.SP_FIKON_CAIXA_SANGRIA
    @chcriacao          numeric(15,0),          -- MOVDISPO.CHCRIACAO da sangria na FIKON
    @estabelecimento    int,                    -- estabelecimento FIKON (FIKON_VINCULO_FILIAL.filial_fikon)
    @caixa_fikon        numeric(15,0) = NULL,   -- chave do disponível (caixa) na FIKON
    @codigo_caixa_fikon varchar(30)   = NULL,   -- código do caixa na FIKON
    @valor              numeric(15,2),          -- positivo
    @datahora           datetime,               -- emissão da sangria na FIKON
    @operador           varchar(100)  = NULL,
    @historico          varchar(200)  = NULL,
    @fechamento         bit           = 0       -- 1 = sangria de fechamento de período
AS
-- Script 44: sangria do caixa FIKON gravada na CXA_SANGRIA como o PDV do Gemco (evento/forma de FIKON_CAIXA_PARAMETRO).
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @evento varchar(30) = 'CAIXA_SANGRIA';
    DECLARE @codfil int, @numcxa numeric(3,0), @codoper numeric(4,0), @nummov numeric(2,0), @abriu bit;
    DECLARE @codeve_sangria numeric(6,0), @codeve_sobra numeric(6,0), @codeve_quebra numeric(6,0), @forma_dinheiro numeric(6,0),
            @status_lancamento numeric(1,0), @tipoped_sobra numeric(1,0), @serie_sobra varchar(3);
    DECLARE @data datetime = CAST(CAST(@datahora AS date) AS datetime);
    DECLARE @numprc numeric(3,0), @seq numeric(6,0), @obs varchar(70);

    IF EXISTS (SELECT 1 FROM dbo.FIKON_INTEGRACAO_CAIXA WHERE CHCRIACAO_FIKON = @chcriacao AND EVENTO = @evento)
    BEGIN
        SELECT 'JA_INTEGRADO' AS RESULTADO, CODFIL, NUMCXA, NUMMOV, DATA, NUMPRC, NUMLAN, VALOR
          FROM dbo.FIKON_INTEGRACAO_CAIXA WHERE CHCRIACAO_FIKON = @chcriacao AND EVENTO = @evento;
        RETURN;
    END

    IF ISNULL(@valor, 0) <= 0 OR @datahora IS NULL OR ISNULL(@chcriacao, 0) <= 0
        THROW 50101, 'Sangria FIKON: chCriacao, valor (positivo) e data/hora são obrigatórios.', 1;

    EXEC dbo.SP_FIKON_CAIXA_CONTEXTO 'Sangria', @estabelecimento, @caixa_fikon, @codigo_caixa_fikon,
         @codfil OUTPUT, @numcxa OUTPUT, @codoper OUTPUT, @codeve_sangria OUTPUT, @codeve_sobra OUTPUT, @codeve_quebra OUTPUT,
         @forma_dinheiro OUTPUT, @status_lancamento OUTPUT, @tipoped_sobra OUTPUT, @serie_sobra OUTPUT;

    SET @obs = LEFT((CASE WHEN @fechamento = 1 THEN 'SANGRIA FECHAMENTO FIKON' ELSE 'SANGRIA FIKON' END) +
                    ISNULL(' ' + NULLIF(LTRIM(RTRIM(@operador)), ''), ''), 70);

    BEGIN TRAN;

    EXEC dbo.SP_FIKON_CAIXA_MOVIMENTO_DIA @codfil, @numcxa, @codoper, @data, 0, @nummov OUTPUT, @abriu OUTPUT;

    -- próximo NUMPRC do caixa no dia (chave da CXA_SANGRIA: CODFIL, DATA, NUMPRC, NUMLAN, NUMCXA)
    SELECT @numprc = ISNULL(MAX(s.NUMPRC), 0) + 1
      FROM dbo.CXA_SANGRIA s WITH (UPDLOCK, HOLDLOCK)
     WHERE s.CODFIL = @codfil AND s.NUMCXA = @numcxa AND s.DATA = @data;

    -- sequência de sangria da filial
    UPDATE dbo.SEQSANGRIA WITH (ROWLOCK) SET @seq = LAST_NUMBER = LAST_NUMBER + 1 WHERE CODFIL = @codfil;
    IF @seq IS NULL
    BEGIN
        SET @seq = 1;
        INSERT INTO dbo.SEQSANGRIA (CODFIL, LAST_NUMBER) VALUES (@codfil, 1);
    END

    INSERT INTO dbo.CXA_SANGRIA
        (CODFIL, NUMCXA, NUMMOV, CODOPER, CODEVE, VALOR, DATA, FORMA, STATUS, NUMPRC, NUMLAN,
         OBSLAN, SEQSANGRIA, IDENTPROC, DTDIGIT)
    VALUES (@codfil, @numcxa, @nummov, @codoper, @codeve_sangria, @valor, @data, @forma_dinheiro, @status_lancamento, @numprc, 1,
         @obs, @seq,
         LEFT('INTEGRADOR FIKON;CHCRIACAO:' + CONVERT(varchar(15), @chcriacao) + ';HORA:' + CONVERT(varchar(8), @datahora, 108) +
              ISNULL(';' + NULLIF(LTRIM(RTRIM(@historico)), ''), ''), 250),
         GETDATE());

    INSERT INTO dbo.FIKON_INTEGRACAO_CAIXA (CHCRIACAO_FIKON, EVENTO, CODFIL, NUMCXA, CODOPER, NUMMOV, DATA, NUMPRC, NUMLAN, VALOR, OPERADOR_FIKON)
    VALUES (@chcriacao, @evento, @codfil, @numcxa, @codoper, @nummov, @data, @numprc, 1, @valor, LEFT(@operador, 100));

    COMMIT;

    SELECT 'INTEGRADO' AS RESULTADO, @codfil AS CODFIL, @numcxa AS NUMCXA, @nummov AS NUMMOV, @data AS DATA,
           @numprc AS NUMPRC, CONVERT(numeric(4,0), 1) AS NUMLAN, @valor AS VALOR;
END
GO

/* ------------------------------- 7. Fundo de troco ------------------------------------------------ */
CREATE OR ALTER PROCEDURE dbo.SP_FIKON_CAIXA_FUNDO_TROCO
    @chcriacao          numeric(15,0),          -- MOVDISPO.CHCRIACAO do suprimento de início de período na FIKON
    @estabelecimento    int,
    @caixa_fikon        numeric(15,0) = NULL,
    @codigo_caixa_fikon varchar(30)   = NULL,
    @valor              numeric(15,2),          -- positivo
    @datahora           datetime,
    @operador           varchar(100)  = NULL
AS
-- Script 44: fundo de troco do caixa FIKON somado no SALDOINI do movimento do dia (CXA_MOVIMENTO).
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @evento varchar(30) = 'CAIXA_FUNDO_TROCO';
    DECLARE @codfil int, @numcxa numeric(3,0), @codoper numeric(4,0), @nummov numeric(2,0), @abriu bit;
    DECLARE @codeve_sangria numeric(6,0), @codeve_sobra numeric(6,0), @codeve_quebra numeric(6,0), @forma_dinheiro numeric(6,0),
            @status_lancamento numeric(1,0), @tipoped_sobra numeric(1,0), @serie_sobra varchar(3);
    DECLARE @data datetime = CAST(CAST(@datahora AS date) AS datetime);

    IF EXISTS (SELECT 1 FROM dbo.FIKON_INTEGRACAO_CAIXA WHERE CHCRIACAO_FIKON = @chcriacao AND EVENTO = @evento)
    BEGIN
        SELECT 'JA_INTEGRADO' AS RESULTADO, CODFIL, NUMCXA, NUMMOV, DATA, VALOR
          FROM dbo.FIKON_INTEGRACAO_CAIXA WHERE CHCRIACAO_FIKON = @chcriacao AND EVENTO = @evento;
        RETURN;
    END

    IF ISNULL(@valor, 0) <= 0 OR @datahora IS NULL OR ISNULL(@chcriacao, 0) <= 0
        THROW 50111, 'Fundo de troco FIKON: chCriacao, valor (positivo) e data/hora são obrigatórios.', 1;

    EXEC dbo.SP_FIKON_CAIXA_CONTEXTO 'Fundo de troco', @estabelecimento, @caixa_fikon, @codigo_caixa_fikon,
         @codfil OUTPUT, @numcxa OUTPUT, @codoper OUTPUT, @codeve_sangria OUTPUT, @codeve_sobra OUTPUT, @codeve_quebra OUTPUT,
         @forma_dinheiro OUTPUT, @status_lancamento OUTPUT, @tipoped_sobra OUTPUT, @serie_sobra OUTPUT;

    BEGIN TRAN;

    -- se abrir o movimento aqui, já abre com o fundo; senão soma (cada período do dia traz o seu fundo)
    EXEC dbo.SP_FIKON_CAIXA_MOVIMENTO_DIA @codfil, @numcxa, @codoper, @data, @valor, @nummov OUTPUT, @abriu OUTPUT;

    IF @abriu = 0
        UPDATE dbo.CXA_MOVIMENTO SET SALDOINI = ISNULL(SALDOINI, 0) + @valor
         WHERE CODFIL = @codfil AND NUMCXA = @numcxa AND NUMMOV = @nummov AND CODOPER = @codoper AND DATAINI = @data;

    INSERT INTO dbo.FIKON_INTEGRACAO_CAIXA (CHCRIACAO_FIKON, EVENTO, CODFIL, NUMCXA, CODOPER, NUMMOV, DATA, VALOR, OPERADOR_FIKON)
    VALUES (@chcriacao, @evento, @codfil, @numcxa, @codoper, @nummov, @data, @valor, LEFT(@operador, 100));

    COMMIT;

    SELECT 'INTEGRADO' AS RESULTADO, @codfil AS CODFIL, @numcxa AS NUMCXA, @nummov AS NUMMOV, @data AS DATA, @valor AS VALOR;
END
GO

SELECT * FROM dbo.FIKON_CAIXA_PARAMETRO;
GO
