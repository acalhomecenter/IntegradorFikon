/* =====================================================================================================
   Script 45 (26/11/2026) - Integração do caixa FIKON -> Gemco: sobra e falta (quebra) de caixa
   Projeto: C:\IntegradorFikon\docs\projeto_integracao_caixa_FIKON_Gemco.md
   Depende do script 44 (FIKON_CAIXA_PARAMETRO, FIKON_CAD_CAIXA (CODIGO_FIKON), FIKON_INTEGRACAO_CAIXA,
   SP_FIKON_CAIXA_CONTEXTO, SP_FIKON_CAIXA_MOVIMENTO_DIA).

   Vale para TODAS as lojas da ACAL: filial, caixa, operador, eventos, forma, status, TIPOPED e série vêm do
   de-para e da FIKON_CAIXA_PARAMETRO (nada fixo na proc).

   Na FIKON, sobra e falta só existem quando a loja usa a conferência cega (divergência digitado x sistema).
   Grava como a conferência de caixa do GemcoCaixa (retaguarda):
     SOBRA -> CXA_LANCTO : evento CODEVE_SOBRA, forma FORMA_DINHEIRO, NUMPED 0, TIPOPED_SOBRA, SERIE_SOBRA,
                           NUMNOT 0, TPNOTA 0, STATUS_LANCAMENTO, NUMPRC = NUMLAN = próximo do caixa no dia.
     FALTA -> CXA_SANGRIA: evento CODEVE_QUEBRA, forma FORMA_DINHEIRO, valor positivo, STATUS_LANCAMENTO,
                           NUMPRC = NUMLAN = próximo do caixa no dia, SEQSANGRIA nulo.
   Dinheiro (e não a forma de sobra do PDV) porque a sangria da FIKON já leva todo o dinheiro da gaveta,
   sobra incluída: vendas em dinheiro + fundo + sobra - falta = sangrias.

   Reenvio do mesmo evento não grava de novo ('JA_INTEGRADO'). Erros sobem como erro (THROW 50121-50122 aqui,
   50102-50104 no contexto). Pode rodar de novo (CREATE OR ALTER).
   ===================================================================================================== */

USE [dbgemco]
GO

CREATE OR ALTER PROCEDURE dbo.SP_FIKON_CAIXA_SOBRA_FALTA
    @chcriacao          numeric(15,0),          -- MOVDISPO.CHCRIACAO da divergência na FIKON
    @estabelecimento    int,                    -- estabelecimento FIKON (FIKON_VINCULO_FILIAL.filial_fikon)
    @caixa_fikon        numeric(15,0) = NULL,   -- chave do disponível (caixa) na FIKON
    @codigo_caixa_fikon varchar(30)   = NULL,   -- código do caixa na FIKON
    @tipo               varchar(10),            -- 'SOBRA' ou 'FALTA'
    @valor              numeric(15,2),          -- positivo
    @datahora           datetime,               -- data/hora da conferência na FIKON
    @operador           varchar(100)  = NULL,
    @historico          varchar(200)  = NULL
AS
-- Script 45: sobra (CXA_LANCTO) e falta (CXA_SANGRIA, quebra) do caixa FIKON, como a conferência do GemcoCaixa.
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @tp varchar(10) = UPPER(LTRIM(RTRIM(ISNULL(@tipo, ''))));
    DECLARE @evento varchar(30) = 'CAIXA_' + @tp;
    DECLARE @codfil int, @numcxa numeric(3,0), @codoper numeric(4,0), @nummov numeric(2,0), @abriu bit;
    DECLARE @codeve_sangria numeric(6,0), @codeve_sobra numeric(6,0), @codeve_quebra numeric(6,0), @forma_dinheiro numeric(6,0),
            @status_lancamento numeric(1,0), @tipoped_sobra numeric(1,0), @serie_sobra varchar(3);
    DECLARE @data datetime = CAST(CAST(@datahora AS date) AS datetime);
    DECLARE @numprc numeric(3,0), @maxsan numeric(3,0), @maxlan numeric(3,0);
    DECLARE @obs varchar(70), @ident varchar(250);

    IF @tp NOT IN ('SOBRA', 'FALTA')
        THROW 50121, 'Sobra/falta FIKON: tipo deve ser SOBRA ou FALTA.', 1;

    IF EXISTS (SELECT 1 FROM dbo.FIKON_INTEGRACAO_CAIXA WHERE CHCRIACAO_FIKON = @chcriacao AND EVENTO = @evento)
    BEGIN
        SELECT 'JA_INTEGRADO' AS RESULTADO, CODFIL, NUMCXA, NUMMOV, DATA, NUMPRC, NUMLAN, VALOR
          FROM dbo.FIKON_INTEGRACAO_CAIXA WHERE CHCRIACAO_FIKON = @chcriacao AND EVENTO = @evento;
        RETURN;
    END

    IF ISNULL(@valor, 0) <= 0 OR @datahora IS NULL OR ISNULL(@chcriacao, 0) <= 0
        THROW 50122, 'Sobra/falta FIKON: chCriacao, valor (positivo) e data/hora são obrigatórios.', 1;

    EXEC dbo.SP_FIKON_CAIXA_CONTEXTO 'Sobra/falta', @estabelecimento, @caixa_fikon, @codigo_caixa_fikon,
         @codfil OUTPUT, @numcxa OUTPUT, @codoper OUTPUT, @codeve_sangria OUTPUT, @codeve_sobra OUTPUT, @codeve_quebra OUTPUT,
         @forma_dinheiro OUTPUT, @status_lancamento OUTPUT, @tipoped_sobra OUTPUT, @serie_sobra OUTPUT;

    SET @obs = LEFT((CASE WHEN @tp = 'SOBRA' THEN 'SOBRA DE CAIXA FIKON' ELSE 'QUEBRA DE CAIXA FIKON' END) +
                    ISNULL(' ' + NULLIF(LTRIM(RTRIM(@operador)), ''), ''), 70);
    SET @ident = LEFT('INTEGRADOR FIKON;CHCRIACAO:' + CONVERT(varchar(15), @chcriacao) + ';HORA:' + CONVERT(varchar(8), @datahora, 108) +
                      ISNULL(';' + NULLIF(LTRIM(RTRIM(@historico)), ''), ''), 250);

    BEGIN TRAN;

    EXEC dbo.SP_FIKON_CAIXA_MOVIMENTO_DIA @codfil, @numcxa, @codoper, @data, 0, @nummov OUTPUT, @abriu OUTPUT;

    -- próximo NUMPRC: a conferência do GemcoCaixa numera depois das sangrias do caixa no dia
    SELECT @maxsan = ISNULL(MAX(s.NUMPRC), 0)
      FROM dbo.CXA_SANGRIA s WITH (UPDLOCK, HOLDLOCK)
     WHERE s.CODFIL = @codfil AND s.NUMCXA = @numcxa AND s.DATA = @data;

    IF @tp = 'SOBRA'
    BEGIN
        -- a chave da CXA_LANCTO é da filial (CODFIL, NUMPED, TIPOPED, NUMNOT, TPNOTA, SERIE, NUMPRC, NUMLAN, DATREF, NUMCOO)
        SELECT @maxlan = ISNULL(MAX(l.NUMPRC), 0)
          FROM dbo.CXA_LANCTO l WITH (UPDLOCK, HOLDLOCK)
         WHERE l.CODFIL = @codfil AND l.NUMPED = 0 AND l.TIPOPED = @tipoped_sobra AND l.NUMNOT = 0 AND l.TPNOTA = 0
           AND l.SERIE = @serie_sobra AND l.DATREF = @data;

        SET @numprc = (CASE WHEN @maxlan > @maxsan THEN @maxlan ELSE @maxsan END) + 1;

        INSERT INTO dbo.CXA_LANCTO
            (CODFIL, DATENT, NUMCXA, NUMMOV, NUMPED, CODOPER, TIPOPED, DATREF, CODEVE, VALLAN, FILORI,
             NUMLAN, NUMNOT, OBSLAN, STATUS, SERIE, NUMPRC, TPNOTA, FORMA, NUMCOO, CODFILCXA, IDENTPROC,
             FLENVBCO, FLDEVOLCHQCXA, FLGERAREEMB, FLENTRFIN, DTDIGIT)
        VALUES (@codfil, @data, @numcxa, @nummov, 0, @codoper, @tipoped_sobra, @data, @codeve_sobra, @valor, @codfil,
             @numprc, 0, @obs, @status_lancamento, @serie_sobra, @numprc, 0, @forma_dinheiro, 0, @codfil, @ident,
             'N', 'N', 'N', 'N', GETDATE());
    END
    ELSE
    BEGIN
        SET @numprc = @maxsan + 1;

        INSERT INTO dbo.CXA_SANGRIA
            (CODFIL, NUMCXA, NUMMOV, CODOPER, CODEVE, VALOR, DATA, FORMA, STATUS, NUMPRC, NUMLAN,
             OBSLAN, SEQSANGRIA, IDENTPROC, DTDIGIT)
        VALUES (@codfil, @numcxa, @nummov, @codoper, @codeve_quebra, @valor, @data, @forma_dinheiro, @status_lancamento, @numprc, @numprc,
             @obs, NULL, @ident, GETDATE());
    END

    INSERT INTO dbo.FIKON_INTEGRACAO_CAIXA (CHCRIACAO_FIKON, EVENTO, CODFIL, NUMCXA, CODOPER, NUMMOV, DATA, NUMPRC, NUMLAN, VALOR, OPERADOR_FIKON)
    VALUES (@chcriacao, @evento, @codfil, @numcxa, @codoper, @nummov, @data, @numprc, @numprc, @valor, LEFT(@operador, 100));

    COMMIT;

    SELECT 'INTEGRADO' AS RESULTADO, @codfil AS CODFIL, @numcxa AS NUMCXA, @nummov AS NUMMOV, @data AS DATA,
           @numprc AS NUMPRC, CONVERT(numeric(4,0), @numprc) AS NUMLAN, @valor AS VALOR;
END
GO

/* ------------------------------- Conferência (somente leitura) ------------------------------------ */
-- SELECT * FROM dbo.FIKON_INTEGRACAO_CAIXA WHERE EVENTO IN ('CAIXA_SOBRA', 'CAIXA_FALTA') ORDER BY ID DESC;
-- SELECT * FROM dbo.CXA_LANCTO  WHERE IDENTPROC LIKE 'INTEGRADOR FIKON%' ORDER BY DATENT DESC;
-- SELECT * FROM dbo.CXA_SANGRIA WHERE IDENTPROC LIKE 'INTEGRADOR FIKON%' ORDER BY DATA DESC;
