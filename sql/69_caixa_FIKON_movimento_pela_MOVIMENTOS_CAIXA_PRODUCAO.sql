/*
  69 - Caixa FIKON: abrir o movimento do caixa pela MOVIMENTOS_CAIXA, como o PDV do Gemco  -  15/12/2026
  Base: PRODUÇÃO (SQLPROD), banco dbgemco.

  Como o PDV do Gemco faz: conecta com o usuário de banco da loja (LOJA15, LOJA1...), grava a abertura do caixa
  (com o fundo de troco em SALDOINI) na MOVIMENTOS_CAIXA e o gatilho MOVIMENTOS_CAIXA_TR_INS cria a CXA_MOVIMENTO
  com a filial do usuário (USUARIOBD_CODFIL). No fechamento, MOVIMENTOS_CAIXA_TR_UPD leva a situação.
  Até aqui a integração FIKON (e o job 17) gravava direto na CXA_MOVIMENTO: os caixas da DM desde 10/12 não aparecem
  na MOVIMENTOS_CAIXA, nem o fundo de troco deles.

  A ApiAcal conecta como "sa", que não está na USUARIOBD_CODFIL: gravar na MOVIMENTOS_CAIXA como "sa" faria o
  gatilho tentar criar a CXA_MOVIMENTO com CODFIL nulo (erro). Por isso a gravação roda como o usuário da loja
  (EXECUTE AS LOGIN), achado na própria USUARIOBD_CODFIL pela filial: nada fixo por loja.

  O que muda:
    1. Nova SP_FIKON_CAIXA_ABRIR_MOVIMENTO: grava a abertura na MOVIMENTOS_CAIXA como o usuário da loja e confere
       que o gatilho criou a CXA_MOVIMENTO.
    2. SP_FIKON_CAIXA_MOVIMENTO_DIA (usada por sangria, fundo de troco, sobra/falta e despesa): abre o movimento
       pela SP nova, em vez de INSERT direto na CXA_MOVIMENTO.
    3. SP_FIKON_CAIXA_FUNDO_TROCO: com o movimento já aberto (por uma sangria que chegou antes, por exemplo), soma
       o fundo no SALDOINI das duas tabelas (o gatilho de alteração do Gemco só repassa a SITUACAO).
    4. Job "Rotinas - 17_INSERE_CXA_MOVIMENTO": os caixas da FIKON (FIKON_CAD_CAIXA) passam a ser abertos pela
       SP_FIKON_CAIXA_MOVIMENTO_DIA; os caixas de cartões continuam como estavam.
  Não muda: os movimentos que já existem (só na CXA_MOVIMENTO). Copiar o histórico exigiria desligar o gatilho do
  Gemco por um instante (trava os PDVs das lojas): fica para um script separado, fora do horário das lojas.

  Segurança: confere o hash das duas procs antes de alterar (se mudaram, para sem gravar nada); guarda as definições
  antigas e o comando antigo do job em BKP69_OBJETOS.
  Como rodar: no SSMS, conectado na PRODUÇÃO como sysadmin (sa), banco dbgemco, executar o script INTEIRO (F5).
*/
SET NOCOUNT ON;
GO

/* 0) Conferência e backup ------------------------------------------------------------------------------------ */
IF CONVERT(varchar(66), HASHBYTES('SHA2_256', OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_CAIXA_MOVIMENTO_DIA'))), 1)
       <> '0xBF8BF2DCC916E5EDF8D81981C6582D138057FB5535B75A35FD739C570E1917E0'
   OR CONVERT(varchar(66), HASHBYTES('SHA2_256', OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_CAIXA_FUNDO_TROCO'))), 1)
       <> '0x1C7E93169C89CD1550C0E9CAC33953CB26C09355A6BE0C838B8D603068BB1079'
BEGIN
    RAISERROR('As procs SP_FIKON_CAIXA_MOVIMENTO_DIA / SP_FIKON_CAIXA_FUNDO_TROCO não são as esperadas (mudaram depois do levantamento). Nada foi alterado.', 16, 1);
    SET NOEXEC ON;   -- os blocos seguintes são só compilados, não executados
END
GO

IF OBJECT_ID('dbo.BKP69_OBJETOS') IS NULL
BEGIN
    CREATE TABLE dbo.BKP69_OBJETOS (OBJETO sysname NOT NULL, DEFINICAO nvarchar(max) NULL, DT_BKP69 datetime NOT NULL DEFAULT GETDATE());
    INSERT INTO dbo.BKP69_OBJETOS (OBJETO, DEFINICAO)
    SELECT 'SP_FIKON_CAIXA_MOVIMENTO_DIA', OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_CAIXA_MOVIMENTO_DIA'))
    UNION ALL
    SELECT 'SP_FIKON_CAIXA_FUNDO_TROCO', OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_CAIXA_FUNDO_TROCO'))
    UNION ALL
    SELECT 'JOB 17_INSERE_CXA_MOVIMENTO', s.command
      FROM msdb.dbo.sysjobs j JOIN msdb.dbo.sysjobsteps s ON s.job_id = j.job_id AND s.step_id = 1
     WHERE j.name = 'Rotinas - 17_INSERE_CXA_MOVIMENTO';
END
GO

/* 1) Abrir o movimento como o PDV do Gemco ------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.SP_FIKON_CAIXA_ABRIR_MOVIMENTO
    @codfil   int,
    @numcxa   numeric(3,0),
    @nummov   numeric(2,0),
    @codoper  numeric(4,0),
    @data     datetime,
    @saldoini numeric(15,2) = 0
AS
-- Script 69: abre o movimento do caixa como o PDV do Gemco: grava na MOVIMENTOS_CAIXA com o usuário de banco da
-- filial (USUARIOBD_CODFIL) e o gatilho MOVIMENTOS_CAIXA_TR_INS cria a CXA_MOVIMENTO com a filial desse usuário.
-- Deve ser chamada dentro da transação de quem chama. Quem chama precisa poder impersonar o login (sysadmin).
BEGIN
    SET NOCOUNT ON;
    DECLARE @login sysname, @sql nvarchar(max), @msg nvarchar(400);

    SELECT TOP (1) @login = sp.name
      FROM dbo.USUARIOBD_CODFIL u
      JOIN sys.server_principals sp ON sp.name = u.USUARIO AND sp.type IN ('S', 'U') AND sp.is_disabled = 0
     WHERE u.CODFIL = @codfil
     ORDER BY sp.name;

    IF @login IS NULL
    BEGIN
        SET @msg = N'Caixa FIKON: a filial ' + CONVERT(nvarchar(5), @codfil) +
                   N' não tem usuário de banco ativo na USUARIOBD_CODFIL; não dá para abrir o movimento como o PDV do Gemco.';
        THROW 50107, @msg, 1;
    END

    SET @sql = N'EXECUTE AS LOGIN = ' + QUOTENAME(@login, '''') + N';
INSERT INTO dbo.MOVIMENTOS_CAIXA
    (NUMCXA, NUMMOV, CODOPER, DATAINI, SITUACAO, DATAFIM, HORAINI, HORAFIM, DATAPR, NR_NF_INI, NR_NF_FIM,
     SALDOINI, STATUS, CODFIL, FLREPLICA, FLINT, FILIAL, FLIMPDAV)
VALUES (@numcxa, @nummov, @codoper, @data, ''I'', NULL, NULL, NULL, NULL, 0, 0,
     ISNULL(@saldoini, 0), NULL, NULL, NULL, NULL, @codfil, ''N'');
REVERT;';

    EXEC sys.sp_executesql @sql,
         N'@numcxa numeric(3,0), @nummov numeric(2,0), @codoper numeric(4,0), @data datetime, @saldoini numeric(15,2), @codfil int',
         @numcxa, @nummov, @codoper, @data, @saldoini, @codfil;

    IF NOT EXISTS (SELECT 1 FROM dbo.CXA_MOVIMENTO
                    WHERE CODFIL = @codfil AND NUMCXA = @numcxa AND NUMMOV = @nummov AND CODOPER = @codoper AND DATAINI = @data)
    BEGIN
        SET @msg = N'Caixa FIKON: o gatilho da MOVIMENTOS_CAIXA não criou a CXA_MOVIMENTO da filial ' + CONVERT(nvarchar(5), @codfil) +
                   N' (usuário ' + @login + N'). Confira a USUARIOBD_CODFIL.';
        THROW 50108, @msg, 1;
    END
END
GO

/* 2) Movimento do caixa no dia ------------------------------------------------------------------------------- */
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
-- Script 69: abre pela MOVIMENTOS_CAIXA, como o PDV do Gemco (SP_FIKON_CAIXA_ABRIR_MOVIMENTO); o gatilho cria a CXA_MOVIMENTO.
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

        EXEC dbo.SP_FIKON_CAIXA_ABRIR_MOVIMENTO @codfil, @numcxa, @nummov, @codoper, @data, @saldoini;
        SET @abriu = 1;
    END
END
GO

/* 3) Fundo de troco ------------------------------------------------------------------------------------------ */
CREATE OR ALTER PROCEDURE dbo.SP_FIKON_CAIXA_FUNDO_TROCO
    @chcriacao          numeric(15,0),          -- MOVDISPO.CHCRIACAO do suprimento de início de período na FIKON
    @estabelecimento    int,
    @caixa_fikon        numeric(15,0) = NULL,
    @codigo_caixa_fikon varchar(30)   = NULL,
    @valor              numeric(15,2),          -- positivo
    @datahora           datetime,
    @operador           varchar(100)  = NULL
AS
-- Script 44: fundo de troco do caixa FIKON somado no SALDOINI do movimento do dia.
-- Script 69: o movimento é aberto pela MOVIMENTOS_CAIXA (como o PDV do Gemco); já aberto, soma nas duas tabelas.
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
    BEGIN
        UPDATE dbo.CXA_MOVIMENTO SET SALDOINI = ISNULL(SALDOINI, 0) + @valor
         WHERE CODFIL = @codfil AND NUMCXA = @numcxa AND NUMMOV = @nummov AND CODOPER = @codoper AND DATAINI = @data;

        -- o MOVIMENTOS_CAIXA_TR_UPD só repassa a SITUACAO: o saldo vai direto nas duas tabelas
        -- (movimento aberto antes do script 69 não tem linha na MOVIMENTOS_CAIXA: o UPDATE não acha nada)
        UPDATE dbo.MOVIMENTOS_CAIXA SET SALDOINI = ISNULL(SALDOINI, 0) + @valor
         WHERE FILIAL = @codfil AND NUMCXA = @numcxa AND NUMMOV = @nummov AND CODOPER = @codoper AND DATAINI = @data;
    END

    INSERT INTO dbo.FIKON_INTEGRACAO_CAIXA (CHCRIACAO_FIKON, EVENTO, CODFIL, NUMCXA, CODOPER, NUMMOV, DATA, VALOR, OPERADOR_FIKON)
    VALUES (@chcriacao, @evento, @codfil, @numcxa, @codoper, @nummov, @data, @valor, LEFT(@operador, 100));

    COMMIT;

    SELECT 'INTEGRADO' AS RESULTADO, @codfil AS CODFIL, @numcxa AS NUMCXA, @nummov AS NUMMOV, @data AS DATA, @valor AS VALOR;
END
GO

/* 4) Job 17: caixas da FIKON abertos pela SP_FIKON_CAIXA_MOVIMENTO_DIA ---------------------------------------- */
IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = 'Rotinas - 17_INSERE_CXA_MOVIMENTO')
BEGIN
    DECLARE @comando nvarchar(max) = N'declare @codfil int
declare @numcxa int
declare @codoper int
declare @fikon bit
declare @data date = cast(getdate() as date)
declare @dataini datetime = cast(cast(getdate() as date) as datetime)
declare @nummov numeric(2,0)
declare @abriu bit

DECLARE CR_CAIXAS CURSOR FOR
        select codfil,numcxa,CODOPERTOTEM,0 from dbgemco..CXA_CAIXAS where  DESCXA like ''%cartoes%''
        union
        -- script 35: caixas/operadores dos lançamentos integrados da FIKON
        -- script 69: abertos pela SP_FIKON_CAIXA_MOVIMENTO_DIA (MOVIMENTOS_CAIXA, como o PDV do Gemco)
        select CODFIL,CAIXA,CODOPER,1 from dbgemco..FIKON_CAD_CAIXA where CAIXA is not null and CODOPER is not null
    OPEN CR_CAIXAS
        FETCH NEXT FROM CR_CAIXAS INTO @codfil,@numcxa,@codoper,@fikon
            WHILE @@FETCH_STATUS = 0
                BEGIN

				if(select count(*) from cxa_lancto where codfil=@codfil and numcxa = @numcxa and CODOPER =@codoper and cast(DATENT as date) = @data) > 0

				   begin

					 if(select count(*) from cxa_movimento where codfil=@codfil and numcxa = @numcxa and CODOPER =@codoper and cast(dataini as date) = @data) = 0
					   begin

					   if @fikon = 1
					   begin
					       begin try
					           begin tran
					           exec dbgemco.dbo.SP_FIKON_CAIXA_MOVIMENTO_DIA @codfil, @numcxa, @codoper, @dataini, 0, @nummov output, @abriu output
					           commit
					       end try
					       begin catch
					           if @@trancount > 0 rollback
					           print ''Caixa FIKON '' + cast(@codfil as varchar(5)) + ''/'' + cast(@numcxa as varchar(5)) + '': '' + error_message()
					       end catch
					   end
					   else
					       insert into dbgemco..cxa_movimento values (@codfil,@numcxa,1,@codoper,@data,''I'',null,null,null,null,0,0,null,null,null,0,null,null,null,null,null,null,null,''N'',null)

					   end


				   end




	        FETCH NEXT FROM CR_CAIXAS INTO
                                @codfil,@numcxa,@codoper,@fikon

                END
    CLOSE CR_CAIXAS
    DEALLOCATE CR_CAIXAS';

    EXEC msdb.dbo.sp_update_jobstep @job_name = N'Rotinas - 17_INSERE_CXA_MOVIMENTO', @step_id = 1, @command = @comando;
    PRINT 'Job 17 atualizado.';
END
ELSE
    PRINT 'Job "Rotinas - 17_INSERE_CXA_MOVIMENTO" não existe neste servidor: passo 4 ignorado.';
GO

/* 5) Conferência --------------------------------------------------------------------------------------------- */
SELECT name, modify_date FROM sys.objects
 WHERE name IN ('SP_FIKON_CAIXA_ABRIR_MOVIMENTO', 'SP_FIKON_CAIXA_MOVIMENTO_DIA', 'SP_FIKON_CAIXA_FUNDO_TROCO');
SELECT u.CODFIL, u.USUARIO, sp.name AS LOGIN_ATIVO
  FROM dbo.USUARIOBD_CODFIL u
  LEFT JOIN sys.server_principals sp ON sp.name = u.USUARIO AND sp.is_disabled = 0
 WHERE u.CODFIL IN (SELECT DISTINCT CODFIL FROM dbo.FIKON_CAD_CAIXA WHERE CAIXA IS NOT NULL);
GO

SET NOEXEC OFF;
GO
