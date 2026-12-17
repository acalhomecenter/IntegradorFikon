/*
  71 - Caixa FIKON: despesa paga pela Tesouraria não vai para o caixa do Gemco  -  15/12/2026
  Base: PRODUÇÃO (SQLPROD), banco dbgemco.

  Erro: "Despesa FIKON: caixa CX Tesouraria DM (1920894) da filial 15 sem de-para em FIKON_CAD_CAIXA".
  Na DM a operadora faz a SANGRIA do caixa do PDV para a Tesouraria com o valor da despesa (essa sangria já entra no
  Gemco, nos caixas 3/4) e depois a TESOURARIA paga a despesa. Levar também a despesa para um caixa do Gemco tiraria o
  mesmo dinheiro duas vezes. DECISÃO do usuário (15/12/2026): despesa paga pela Tesouraria não vai para o Gemco.

  O que muda (sem nada fixo por loja: vale para qualquer caixa da FIKON marcado assim):
    1. FIKON_CAD_CAIXA: linha "sem caixa no Gemco" para o CX Tesouraria DM (filial 15, CODIGO_FIKON 'CX Tesouraria DM',
       CAIXA_FIKON 1920894, SERIE/CAIXA/CODOPER nulos). Quem usa a FIKON_CAD_CAIXA (cupom, pré-venda, job 17, contexto do
       caixa) filtra CAIXA não nulo ou a série: essa linha não muda nada para eles.
    2. SP_FIKON_CAIXA_DESPESA: se o caixa da FIKON estiver marcado assim (e não tiver outra linha com caixa do Gemco),
       devolve RESULTADO 'NAO_INTEGRA' sem gravar nada no Gemco. A ApiAcal trata como sucesso e a FIKON dá a pendência
       por processada. Sangria/fundo de troco/sobra/falta continuam exigindo o de-para (se a Tesouraria um dia mandar
       sangria, dá o erro de sempre, de propósito).
  Depois de rodar: reprocessar na FIKON as 3 despesas que ficaram em falha (scratchpad
  docs/etapa2-fikon-caixa/5_scratchpad-reprocessar-despesas-tesouraria.js): 2351897, 2352168 e 2352181.

  Segurança: confere o hash da SP_FIKON_CAIXA_DESPESA antes de alterar (se mudou, para sem gravar nada) e guarda a
  definição antiga em BKP71_OBJETOS. A linha da FIKON_CAD_CAIXA só é incluída se ainda não existir.
  Como rodar: no SSMS, conectado na PRODUÇÃO, banco dbgemco, executar o script INTEIRO (F5).
*/
SET NOCOUNT ON;
GO

/* 0) Conferência e backup ------------------------------------------------------------------------------------ */
DECLARE @hash varchar(66) = CONVERT(varchar(66), HASHBYTES('SHA2_256', OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_CAIXA_DESPESA'))), 1);
PRINT 'Hash atual da SP_FIKON_CAIXA_DESPESA: ' + ISNULL(@hash, '(não existe)');
IF @hash IS NULL OR OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_CAIXA_DESPESA')) LIKE '%NAO_INTEGRA%'
   OR OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_CAIXA_DESPESA')) NOT LIKE '%Script 54: despesa paga com dinheiro do caixa FIKON%'
BEGIN
    RAISERROR('A SP_FIKON_CAIXA_DESPESA não é a versão esperada (script 54) ou já tem o ajuste. Nada foi alterado.', 16, 1);
    SET NOEXEC ON;   -- os blocos seguintes são só compilados, não executados
END
GO

IF OBJECT_ID('dbo.BKP71_OBJETOS') IS NULL
BEGIN
    CREATE TABLE dbo.BKP71_OBJETOS (OBJETO sysname NOT NULL, DEFINICAO nvarchar(max) NULL, DT_BKP71 datetime NOT NULL DEFAULT GETDATE());
    INSERT INTO dbo.BKP71_OBJETOS (OBJETO, DEFINICAO)
    SELECT 'SP_FIKON_CAIXA_DESPESA', OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_CAIXA_DESPESA'));
END
GO

/* 1) De-para "sem caixa no Gemco" para a Tesouraria da DM ---------------------------------------------------- */
IF NOT EXISTS (SELECT 1 FROM dbo.FIKON_CAD_CAIXA WHERE CODFIL = 15 AND CAIXA_FIKON = 1920894)
    INSERT INTO dbo.FIKON_CAD_CAIXA (CODFIL, SERIE, CAIXA, CODOPER, CODIGO_FIKON, CAIXA_FIKON)
    VALUES (15, NULL, NULL, NULL, 'CX Tesouraria DM', 1920894);
GO

/* 2) Despesa ------------------------------------------------------------------------------------------------- */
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
-- Script 71: caixa da FIKON marcado na FIKON_CAD_CAIXA sem caixa do Gemco (CAIXA nulo, ex.: Tesouraria) não integra
-- (o dinheiro já saiu do caixa do PDV pela sangria para a Tesouraria): devolve NAO_INTEGRA sem gravar nada.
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
    DECLARE @codfil_vinculo int;

    IF EXISTS (SELECT 1 FROM dbo.FIKON_INTEGRACAO_CAIXA WHERE CHCRIACAO_FIKON = @chcriacao AND EVENTO = @evento)
    BEGIN
        SELECT 'JA_INTEGRADO' AS RESULTADO, CODFIL, NUMCXA, NUMMOV, DATA, NUMPRC, NUMLAN, VALOR
          FROM dbo.FIKON_INTEGRACAO_CAIXA WHERE CHCRIACAO_FIKON = @chcriacao AND EVENTO = @evento;
        RETURN;
    END

    SET @codigo_despesa = NULLIF(LTRIM(RTRIM(ISNULL(@codigo_despesa, ''))), '');
    IF ISNULL(@valor, 0) <= 0 OR @datahora IS NULL OR ISNULL(@chcriacao, 0) <= 0 OR @codigo_despesa IS NULL
        THROW 50101, 'Despesa FIKON: chCriacao, valor (positivo), data/hora e código da despesa são obrigatórios.', 1;

    -- script 71: caixa da FIKON sem caixa no Gemco (ex.: Tesouraria) -> não integra
    SELECT TOP (1) @codfil_vinculo = v.filial_genco FROM dbo.FIKON_VINCULO_FILIAL v WHERE v.filial_fikon = @estabelecimento;
    IF @codfil_vinculo IS NOT NULL
       AND EXISTS (SELECT 1 FROM dbo.FIKON_CAD_CAIXA c
                    WHERE c.CODFIL = @codfil_vinculo AND c.CAIXA IS NULL
                      AND ((@caixa_fikon IS NOT NULL AND c.CAIXA_FIKON = @caixa_fikon)
                        OR (@codigo_caixa_fikon IS NOT NULL AND UPPER(LTRIM(RTRIM(c.CODIGO_FIKON))) = UPPER(LTRIM(RTRIM(@codigo_caixa_fikon))))))
       AND NOT EXISTS (SELECT 1 FROM dbo.FIKON_CAD_CAIXA c
                        WHERE c.CODFIL = @codfil_vinculo AND c.CAIXA IS NOT NULL
                          AND ((@caixa_fikon IS NOT NULL AND c.CAIXA_FIKON = @caixa_fikon)
                            OR (@codigo_caixa_fikon IS NOT NULL AND UPPER(LTRIM(RTRIM(c.CODIGO_FIKON))) = UPPER(LTRIM(RTRIM(@codigo_caixa_fikon))))))
    BEGIN
        SELECT 'NAO_INTEGRA' AS RESULTADO, @codfil_vinculo AS CODFIL, CONVERT(numeric(3,0), NULL) AS NUMCXA,
               CONVERT(numeric(2,0), NULL) AS NUMMOV, @data AS DATA, CONVERT(numeric(3,0), NULL) AS NUMPRC,
               CONVERT(numeric(4,0), NULL) AS NUMLAN, @valor AS VALOR, CONVERT(numeric(6,0), NULL) AS CODEVE;
        RETURN;
    END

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

SET NOEXEC OFF;
GO

/* 3) Conferência --------------------------------------------------------------------------------------------- */
SELECT ID, CODFIL, SERIE, CAIXA, CODOPER, CODIGO_FIKON, CAIXA_FIKON FROM dbo.FIKON_CAD_CAIXA WHERE CODFIL = 15 ORDER BY ID;
SELECT name, modify_date FROM sys.objects WHERE name = 'SP_FIKON_CAIXA_DESPESA';
GO
