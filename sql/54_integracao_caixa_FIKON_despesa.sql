/* =====================================================================================================
   Script 54 (30/11/2026) - Integração de caixa FIKON -> Gemco: despesa paga com dinheiro do caixa (CAIXA_DESPESA)
   Depende do script 44 (FIKON_CAIXA_PARAMETRO, FIKON_INTEGRACAO_CAIXA, SP_FIKON_CAIXA_CONTEXTO, SP_FIKON_CAIXA_MOVIMENTO_DIA).

   Na FIKON a despesa é um pedido de Provisão de Despesa (recurso "Desp Água", "Desp Combustível"...) baixado com
   dinheiro de um disponível do tipo caixa (no PDV ou pela retaguarda). No Gemco a loja lança essa saída na
   CXA_SANGRIA com um evento de despesa (ex.: 133 Vale Refeição, 106 Refeição e Café, 127 Condução...).

   O que cria (vale para todas as filiais, nada fixo na proc):
     1. FIKON_CAIXA_PARAMETRO.CODEVE_DESPESA - evento padrão da despesa (linha da filial, senão CODFIL 0). Usado quando o
                                     recurso de despesa da FIKON não tem de-para. Carga inicial do padrão: evento
                                     "DESP.COM." (89 DESPESAS COMERCIAIS) — troque se o financeiro preferir outro.
     2. FIKON_CAIXA_DESPESA_EVENTO   - de-para: código do recurso de despesa na FIKON -> evento do Gemco (CXA_EVENTO).
                                     Começa vazio; o financeiro cadastra os que quiser separar (sem de-para = padrão).
     3. SP_FIKON_CAIXA_DESPESA       - grava a despesa na CXA_SANGRIA (mesmo molde da SP_FIKON_CAIXA_SANGRIA), com o evento
                                     do de-para ou o padrão, e registra em FIKON_INTEGRACAO_CAIXA (EVENTO 'CAIXA_DESPESA').
                                     Reenvio não grava de novo ('JA_INTEGRADO').
   Pode rodar de novo.
   ===================================================================================================== */

USE [dbgemco]
GO

/* ------------------------------- 1. Evento padrão da despesa -------------------------------------- */
IF COL_LENGTH('dbo.FIKON_CAIXA_PARAMETRO', 'CODEVE_DESPESA') IS NULL
    ALTER TABLE dbo.FIKON_CAIXA_PARAMETRO ADD CODEVE_DESPESA numeric(6,0) NULL;  -- evento padrão da despesa (CXA_SANGRIA)
GO

IF EXISTS (SELECT 1 FROM dbo.FIKON_CAIXA_PARAMETRO WHERE CODFIL = 0 AND CODEVE_DESPESA IS NULL)
BEGIN
    DECLARE @desp numeric(6,0), @qt int;
    SELECT @qt = COUNT(*), @desp = MAX(CODEVE) FROM dbo.CXA_EVENTO WHERE RESEVE = 'DESP.COM.' AND FLTPEVENTO = 'M';
    IF @qt = 1
        UPDATE dbo.FIKON_CAIXA_PARAMETRO SET CODEVE_DESPESA = @desp, DTALTERACAO = GETDATE() WHERE CODFIL = 0;
    ELSE
        PRINT 'Atenção: evento padrão de despesa (RESEVE DESP.COM.) não encontrado ou repetido. Preencha FIKON_CAIXA_PARAMETRO.CODEVE_DESPESA (CODFIL 0) manualmente.';
END
GO

/* ------------------------------- 2. De-para recurso de despesa FIKON -> evento Gemco --------------- */
IF OBJECT_ID('dbo.FIKON_CAIXA_DESPESA_EVENTO') IS NULL
BEGIN
    CREATE TABLE dbo.FIKON_CAIXA_DESPESA_EVENTO (
        CODIGO_DESPESA_FIKON varchar(60)  NOT NULL CONSTRAINT PK_FIKON_CAIXA_DESPESA_EVENTO PRIMARY KEY, -- RECURSO.CODIGO na FIKON (ex.: 'Desp Água')
        CODEVE               numeric(6,0) NOT NULL,   -- evento da CXA_EVENTO
        OBS                  varchar(200) NULL,
        DTINCLUSAO           datetime     NOT NULL CONSTRAINT DF_FIKON_CAIXA_DESPESA_EVENTO_DT DEFAULT (GETDATE())
    );
END
GO

/* ------------------------------- 3. Despesa ------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.SP_FIKON_CAIXA_DESPESA
    @chcriacao          numeric(15,0),          -- MOVDISPO.CHCRIACAO do pagamento da despesa na FIKON
    @estabelecimento    int,                    -- estabelecimento FIKON (FIKON_VINCULO_FILIAL.filial_fikon)
    @caixa_fikon        numeric(15,0) = NULL,   -- chave do disponível (caixa) de onde saiu o dinheiro
    @codigo_caixa_fikon varchar(30)   = NULL,   -- código do caixa na FIKON
    @valor              numeric(15,2),          -- positivo
    @datahora           datetime,               -- emissão do pagamento na FIKON
    @operador           varchar(100)  = NULL,
    @historico          varchar(200)  = NULL,
    @codigo_despesa     varchar(60),            -- RECURSO.CODIGO da despesa na FIKON
    @nome_despesa       varchar(100)  = NULL    -- RECURSO.NOME da despesa na FIKON
AS
-- Script 54: despesa paga com dinheiro do caixa FIKON gravada na CXA_SANGRIA, como as despesas que a loja lança no Gemco.
-- Evento: de-para FIKON_CAIXA_DESPESA_EVENTO pelo código do recurso; sem de-para, FIKON_CAIXA_PARAMETRO.CODEVE_DESPESA.
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @evento varchar(30) = 'CAIXA_DESPESA';
    DECLARE @codfil int, @numcxa numeric(3,0), @codoper numeric(4,0), @nummov numeric(2,0), @abriu bit;
    DECLARE @codeve_sangria numeric(6,0), @codeve_sobra numeric(6,0), @codeve_quebra numeric(6,0), @forma_dinheiro numeric(6,0),
            @status_lancamento numeric(1,0), @tipoped_sobra numeric(1,0), @serie_sobra varchar(3);
    DECLARE @codeve_despesa numeric(6,0), @msg varchar(400);
    DECLARE @data datetime = CAST(CAST(@datahora AS date) AS datetime);
    DECLARE @numprc numeric(3,0), @seq numeric(6,0), @obs varchar(70);

    IF EXISTS (SELECT 1 FROM dbo.FIKON_INTEGRACAO_CAIXA WHERE CHCRIACAO_FIKON = @chcriacao AND EVENTO = @evento)
    BEGIN
        SELECT 'JA_INTEGRADO' AS RESULTADO, CODFIL, NUMCXA, NUMMOV, DATA, NUMPRC, NUMLAN, VALOR
          FROM dbo.FIKON_INTEGRACAO_CAIXA WHERE CHCRIACAO_FIKON = @chcriacao AND EVENTO = @evento;
        RETURN;
    END

    SET @codigo_despesa = NULLIF(LTRIM(RTRIM(ISNULL(@codigo_despesa, ''))), '');
    IF ISNULL(@valor, 0) <= 0 OR @datahora IS NULL OR ISNULL(@chcriacao, 0) <= 0 OR @codigo_despesa IS NULL
        THROW 50101, 'Despesa FIKON: chCriacao, valor (positivo), data/hora e código da despesa são obrigatórios.', 1;

    EXEC dbo.SP_FIKON_CAIXA_CONTEXTO 'Despesa', @estabelecimento, @caixa_fikon, @codigo_caixa_fikon,
         @codfil OUTPUT, @numcxa OUTPUT, @codoper OUTPUT, @codeve_sangria OUTPUT, @codeve_sobra OUTPUT, @codeve_quebra OUTPUT,
         @forma_dinheiro OUTPUT, @status_lancamento OUTPUT, @tipoped_sobra OUTPUT, @serie_sobra OUTPUT;

    -- evento: de-para do recurso; senão o padrão da filial (ou CODFIL 0)
    SELECT @codeve_despesa = d.CODEVE
      FROM dbo.FIKON_CAIXA_DESPESA_EVENTO d
     WHERE UPPER(LTRIM(RTRIM(d.CODIGO_DESPESA_FIKON))) = UPPER(@codigo_despesa);

    IF @codeve_despesa IS NULL
        SELECT TOP (1) @codeve_despesa = p.CODEVE_DESPESA
          FROM dbo.FIKON_CAIXA_PARAMETRO p
         WHERE p.CODFIL IN (@codfil, 0) AND p.CODEVE_DESPESA IS NOT NULL
         ORDER BY CASE WHEN p.CODFIL = @codfil THEN 0 ELSE 1 END;

    IF @codeve_despesa IS NULL
    BEGIN
        SET @msg = 'Despesa FIKON: recurso ' + @codigo_despesa + ' sem de-para em FIKON_CAIXA_DESPESA_EVENTO e sem evento padrão ' +
                   '(FIKON_CAIXA_PARAMETRO.CODEVE_DESPESA) para a filial ' + CONVERT(varchar(5), @codfil) + '.';
        THROW 50106, @msg, 1;
    END
    -- o evento tem de existir e ser de movimento (FLTPEVENTO 'M'), como os eventos de despesa que a loja usa na CXA_SANGRIA
    IF NOT EXISTS (SELECT 1 FROM dbo.CXA_EVENTO WHERE CODEVE = @codeve_despesa AND FLTPEVENTO = 'M')
    BEGIN
        SET @msg = 'Despesa FIKON: evento ' + CONVERT(varchar(6), @codeve_despesa) + ' (despesa ' + @codigo_despesa +
                   ') não existe na CXA_EVENTO ou não é evento de movimento (FLTPEVENTO M).';
        THROW 50107, @msg, 1;
    END

    SET @obs = LEFT('DESPESA FIKON ' + ISNULL(NULLIF(LTRIM(RTRIM(@nome_despesa)), ''), @codigo_despesa) +
                    ISNULL(' ' + NULLIF(LTRIM(RTRIM(@operador)), ''), ''), 70);

    BEGIN TRAN;

    EXEC dbo.SP_FIKON_CAIXA_MOVIMENTO_DIA @codfil, @numcxa, @codoper, @data, 0, @nummov OUTPUT, @abriu OUTPUT;

    -- próximo NUMPRC do caixa no dia (chave da CXA_SANGRIA: CODFIL, DATA, NUMPRC, NUMLAN, NUMCXA)
    SELECT @numprc = ISNULL(MAX(s.NUMPRC), 0) + 1
      FROM dbo.CXA_SANGRIA s WITH (UPDLOCK, HOLDLOCK)
     WHERE s.CODFIL = @codfil AND s.NUMCXA = @numcxa AND s.DATA = @data;

    -- sequência de sangria da filial (a despesa é uma saída da CXA_SANGRIA, como no Gemco)
    UPDATE dbo.SEQSANGRIA WITH (ROWLOCK) SET @seq = LAST_NUMBER = LAST_NUMBER + 1 WHERE CODFIL = @codfil;
    IF @seq IS NULL
    BEGIN
        SET @seq = 1;
        INSERT INTO dbo.SEQSANGRIA (CODFIL, LAST_NUMBER) VALUES (@codfil, 1);
    END

    INSERT INTO dbo.CXA_SANGRIA
        (CODFIL, NUMCXA, NUMMOV, CODOPER, CODEVE, VALOR, DATA, FORMA, STATUS, NUMPRC, NUMLAN,
         OBSLAN, SEQSANGRIA, IDENTPROC, DTDIGIT)
    VALUES (@codfil, @numcxa, @nummov, @codoper, @codeve_despesa, @valor, @data, @forma_dinheiro, @status_lancamento, @numprc, 1,
         @obs, @seq,
         LEFT('INTEGRADOR FIKON;DESPESA:' + @codigo_despesa + ';CHCRIACAO:' + CONVERT(varchar(15), @chcriacao) +
              ';HORA:' + CONVERT(varchar(8), @datahora, 108) + ISNULL(';' + NULLIF(LTRIM(RTRIM(@historico)), ''), ''), 250),
         GETDATE());

    INSERT INTO dbo.FIKON_INTEGRACAO_CAIXA (CHCRIACAO_FIKON, EVENTO, CODFIL, NUMCXA, CODOPER, NUMMOV, DATA, NUMPRC, NUMLAN, VALOR, OPERADOR_FIKON)
    VALUES (@chcriacao, @evento, @codfil, @numcxa, @codoper, @nummov, @data, @numprc, 1, @valor, LEFT(@operador, 100));

    COMMIT;

    SELECT 'INTEGRADO' AS RESULTADO, @codfil AS CODFIL, @numcxa AS NUMCXA, @nummov AS NUMMOV, @data AS DATA,
           @numprc AS NUMPRC, CONVERT(numeric(4,0), 1) AS NUMLAN, @valor AS VALOR, @codeve_despesa AS CODEVE;
END
GO

-- Conferência
SELECT CODFIL, CODEVE_SANGRIA, CODEVE_SOBRA, CODEVE_QUEBRA, CODEVE_DESPESA FROM dbo.FIKON_CAIXA_PARAMETRO;
SELECT * FROM dbo.FIKON_CAIXA_DESPESA_EVENTO;
GO

/* Exemplo de de-para (rodar à parte, com os eventos que o financeiro definir):
INSERT INTO dbo.FIKON_CAIXA_DESPESA_EVENTO (CODIGO_DESPESA_FIKON, CODEVE, OBS) VALUES
    ('Desp Condução Estac Táxi', 123, 'CONDUCAO LOJAS FISICAS'),
    ('Desp Material Limpeza',     68, 'CONSERVACAO E MANUTENCAO');
*/
