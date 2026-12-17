/*
  55 - Cupom FIKON (venda de PDV) não mexe mais na reserva física (RESFIS)  -  01/12/2026
  Base: PRODUÇÃO (SQLPROD), banco dbgemco. Testado antes no DEV (DB-TREINO), com as mesmas procedures.

  Problema: CAD_PRODLOC da filial 15 com RESFIS negativo (204 produtos, -452 em 01/12/2026).
    - SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA baixava FISICO e também RESFIS a cada item de cupom:
      exec SPU_PROLOCI ..., @qtcompbaixa (FISICO), @qtcompbaixa (RESFIS).
      Cupom de PDV (NUMPED 999999) não tem pedido, então não tem reserva para baixar. No Gemco, a venda de PDV
      baixa só o FISICO. Cada item vendido no PDV FIKON tirava 1 da reserva: o RESFIS ficava negativo ou
      "comia" a reserva de um pedido do Gemco. Esse pedido, quando fosse faturado ou cancelado, levaria o
      RESFIS para negativo.
    - SP_FIKON_CANCELAR_NOTA, ao cancelar o cupom, devolvia a reserva (+RESFIS). Essa parte é certa para
      a nota de pedido, que volta a ficar reservado, mas não para o cupom.
    - Em 182 dos 204 produtos, o RESFIS negativo é exatamente a soma das baixas dos cupons FIKON
      (séries U05/U06, de 18/11 a 27/11/2026). Os outros 11 produtos negativos vêm do próprio Gemco
      (cancelamento de pedido e nota de saída do depósito): não são da integração e este script não mexe neles.

  O que o script faz:
    1. Confere a versão das duas procedures (hash) e guarda as cópias _BKP55. Se algo estiver diferente,
       nada é alterado.
    2. SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA: baixa só o FISICO. O extrato passa a registrar só FISICO.
       SP_FIKON_CANCELAR_NOTA: a devolução da reserva (+RESFIS) e o extrato dela passam a valer só para a
       nota de pedido (NUMPED <> 999999). A entrada do FISICO no cancelamento não muda.
    3. Acerto do RESFIS: devolve, por filial e produto, exatamente o que os cupons FIKON tiraram, descontado
       o que os cancelamentos de cupom devolveram. A conta sai do MOV_EXTRATOPROD.
       Prévia em 01/12: filial 15, 205 produtos, +418 (189 ficam com 0 e 16 positivos, que são reservas de
       pedidos do Gemco consumidas pelos cupons). Filial 502, 1 produto, +1.
       Cada acerto grava uma linha no MOV_EXTRATOPROD com ROTINA 'ACERTO RESFIS SCRIPT 55'. Se o script for
       rodado de novo, o produto já acertado é pulado.

  Como rodar: no SSMS, conectado na PRODUÇÃO, banco dbgemco, executar o script INTEIRO (F5).
  Para voltar atrás nas procedures: abrir a cópia _BKP55, trocar o nome pelo original e executar como ALTER.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

/* ===================== 1. Conferência da versão e cópias de segurança ===================== */
DECLARE @cupom    nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA'));
DECLARE @cancelar nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_CANCELAR_NOTA'));

IF CHARINDEX(N'script 55', ISNULL(@cupom, N'')) > 0 AND CHARINDEX(N'script 55', ISNULL(@cancelar, N'')) > 0
BEGIN
    PRINT 'Procedures ja estao na versao do script 55: segue para o acerto do RESFIS.';
END
ELSE IF @cupom IS NULL OR @cancelar IS NULL
     OR HASHBYTES('SHA2_256', @cupom)    <> 0x56DFBE1459DFF162A347CA5082BD491B68FB4110F226760BEE9FD8139F0A6403
     OR HASHBYTES('SHA2_256', @cancelar) <> 0x86D37BFD01B20377E24D798B051DE01B04356AAD25857C37284B954C25F974E3
BEGIN
    RAISERROR('Nada foi alterado: SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA ou SP_FIKON_CANCELAR_NOTA esta numa versao diferente da esperada.', 16, 1);
    SET NOEXEC ON;
END
ELSE
BEGIN
    DECLARE @bkp nvarchar(max);

    IF OBJECT_ID('dbo.SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA_BKP55') IS NULL
    BEGIN
        SET @bkp = REPLACE(@cupom, N'[dbo].[SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA]', N'[dbo].[SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA_BKP55]');
        EXEC sys.sp_executesql @bkp;
    END

    IF OBJECT_ID('dbo.SP_FIKON_CANCELAR_NOTA_BKP55') IS NULL
    BEGIN
        SET @bkp = REPLACE(@cancelar, N'[dbo].[SP_FIKON_CANCELAR_NOTA]', N'[dbo].[SP_FIKON_CANCELAR_NOTA_BKP55]');
        EXEC sys.sp_executesql @bkp;
    END

    IF OBJECT_ID('dbo.SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA_BKP55') IS NULL OR OBJECT_ID('dbo.SP_FIKON_CANCELAR_NOTA_BKP55') IS NULL
    BEGIN
        RAISERROR('Nao foi possivel guardar as copias de seguranca. Nada foi alterado.', 16, 1);
        SET NOEXEC ON;
    END
    ELSE
        PRINT 'Copias guardadas: SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA_BKP55 e SP_FIKON_CANCELAR_NOTA_BKP55.';
END
GO

/* ===================== 2. Ajuste das procedures ===================== */
DECLARE @crlf nchar(2) = NCHAR(13) + NCHAR(10);
DECLARE @cupom    nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA'));
DECLARE @cancelar nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_CANCELAR_NOTA'));

IF CHARINDEX(N'script 55', @cupom) = 0
BEGIN
    -- CREATE -> ALTER (a definição gravada começa com CREATE PROC)
    SET @cupom = STUFF(@cupom, CHARINDEX(N'CREATE', @cupom), 6, N'ALTER');

    SET @cupom = REPLACE(@cupom,
        N'-- Reescrita em 10/11/2026',
        N'-- script 55 (01/12/2026): cupom de PDV (NUMPED 999999) nao tem pedido, entao nao tem reserva: baixa so o FISICO.' + @crlf
      + N'-- Antes baixava tambem o RESFIS e deixava a reserva negativa (filial 15, 18 a 27/11/2026).' + @crlf
      + N'-- Reescrita em 10/11/2026');

    SET @cupom = REPLACE(@cupom,
        N'exec SPU_PROLOCI 1, @codfil, ''L'', @coditprod, @qtcompbaixa, @qtcompbaixa,',
        N'exec SPU_PROLOCI 1, @codfil, ''L'', @coditprod, @qtcompbaixa, 0,');   -- sem comentário: o resto da linha são os outros parâmetros

    SET @cupom = REPLACE(@cupom,
        N'''FISICO;RESFIS;'', ''N'',   @fisico-@qtcomp,  @resfis-@qtcomp ,',
        N'''FISICO;'', ''N'',   @fisico-@qtcomp,  @resfis ,');

    SET @cupom = REPLACE(@cupom,
        N'+'', -''+convert(varchar,@qtcomp)+'', -''+convert(varchar,@qtcomp)+'', 0,',
        N'+'', -''+convert(varchar,@qtcomp)+'', 0, 0,');

    IF CHARINDEX(N'@qtcompbaixa, @qtcompbaixa', @cupom) > 0 OR CHARINDEX(N'''FISICO;RESFIS;''', @cupom) > 0
       OR CHARINDEX(N'script 55', @cupom) = 0 OR LEFT(LTRIM(@cupom), 5) <> N'ALTER'
    BEGIN
        RAISERROR('SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA: troca de texto nao saiu como esperado. Procedure nao alterada.', 16, 1);
        SET NOEXEC ON;
    END
    ELSE
    BEGIN
        EXEC sys.sp_executesql @cupom;
        PRINT 'SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA alterada (cupom baixa so o FISICO).';
    END
END
GO

DECLARE @crlf nchar(2) = NCHAR(13) + NCHAR(10);
DECLARE @cancelar nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_CANCELAR_NOTA'));

IF CHARINDEX(N'script 55', @cancelar) = 0
BEGIN
    SET @cancelar = STUFF(@cancelar, CHARINDEX(N'CREATE', @cancelar), 6, N'ALTER');

    SET @cancelar = REPLACE(@cancelar,
        N'-- script 27 (19/11/2026): cupom',
        N'-- script 55 (01/12/2026): a devolucao da reserva (+RESFIS) no cancelamento vale so para nota de pedido.' + @crlf
      + N'-- Cupom de PDV (NUMPED 999999) nao tem reserva: antes o cancelamento do cupom criava RESFIS.' + @crlf
      + N'-- script 27 (19/11/2026): cupom');

    SET @cancelar = REPLACE(@cancelar,
        N'exec SPU_PROLOCI 1, @codfil, @tpdep, @coditprod, 0, @qtcomp,',
        N'if (@numpedven <> 999999) exec SPU_PROLOCI 1, @codfil, @tpdep, @coditprod, 0, @qtcomp,');

    SET @cancelar = REPLACE(@cancelar,
        N'-- insert na mov_extrato' + @crlf,
        N'-- insert na mov_extrato (script 55: so nota de pedido; cupom nao tem reserva)' + @crlf
      + N'                        if (@numpedven <> 999999)' + @crlf);

    IF CHARINDEX(N'if (@numpedven <> 999999) exec SPU_PROLOCI', @cancelar) = 0
       OR CHARINDEX(N'(script 55: so nota de pedido', @cancelar) = 0
       OR LEFT(LTRIM(@cancelar), 5) <> N'ALTER'
    BEGIN
        RAISERROR('SP_FIKON_CANCELAR_NOTA: troca de texto nao saiu como esperado. Procedure nao alterada.', 16, 1);
        SET NOEXEC ON;
    END
    ELSE
    BEGIN
        EXEC sys.sp_executesql @cancelar;
        PRINT 'SP_FIKON_CANCELAR_NOTA alterada (cancelamento de cupom nao devolve RESFIS).';
    END
END
GO

/* ===================== 3. Acerto do RESFIS ===================== */
IF CHARINDEX(N'script 55', OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_INTEGRA_CUPOM_MOV_ITSAIDA'))) = 0
   OR CHARINDEX(N'script 55', OBJECT_DEFINITION(OBJECT_ID('dbo.SP_FIKON_CANCELAR_NOTA'))) = 0
BEGIN
    RAISERROR('Procedures nao estao na versao do script 55: acerto do RESFIS nao foi feito.', 16, 1);
    SET NOEXEC ON;
END
GO

DECLARE @acerto TABLE (CODFIL numeric(3,0), CODITPROD numeric(10,0), QTDE numeric(15,3), PRIMARY KEY (CODFIL, CODITPROD));

-- O que os cupons FIKON tiraram do RESFIS menos o que os cancelamentos de cupom devolveram, por filial e produto.
INSERT INTO @acerto (CODFIL, CODITPROD, QTDE)
SELECT e.CODFIL, e.CODITPROD, -SUM(e.RESFISPOS - e.RESFIS)
  FROM MOV_EXTRATOPROD e WITH (NOLOCK)
 WHERE e.DTPROC >= '2026-11-01'
   AND e.NUMPED = 999999
   AND e.CAMPOSATUALIZADO LIKE '%RESFIS%'
   AND (   (e.IDENTPROC = 'INTEGRADOR FIKON' AND e.ROTINA = 'GRAVAITENSNOTAFISCAL')
        OR (e.IDENTPROC = 'REALIZADO PELO INTEGRADOR FIKON' AND e.ROTINA = 'CANCELANOTAFISCAL'))
 GROUP BY e.CODFIL, e.CODITPROD
HAVING SUM(e.RESFISPOS - e.RESFIS) <> 0;

-- Produto já acertado (script rodado de novo) fica de fora. A linha do acerto vai com NUMPED 999999, o mesmo
-- dos cupons que ela desfaz: o MOV_EXTRATOPROD só tem índice por NUMPED.
DELETE a FROM @acerto a
 WHERE EXISTS (SELECT 1 FROM MOV_EXTRATOPROD x WITH (NOLOCK)
                WHERE x.NUMPED = 999999 AND x.ROTINA = 'ACERTO RESFIS SCRIPT 55'
                  AND x.CODFIL = a.CODFIL AND x.CODITPROD = a.CODITPROD);

DECLARE @codfil numeric(3,0), @coditprod numeric(10,0), @qt numeric(15,3), @fisico numeric(15,3), @resfis numeric(15,3);
DECLARE @qtd_produtos int, @qtd_total numeric(15,3);

SELECT @qtd_produtos = COUNT(*), @qtd_total = ISNULL(SUM(QTDE), 0) FROM @acerto;   -- PRINT não aceita subconsulta
PRINT 'Produtos a acertar: ' + CONVERT(varchar(10), @qtd_produtos)
    + ' / quantidade devolvida ao RESFIS: ' + CONVERT(varchar(20), @qtd_total);

BEGIN TRAN;

DECLARE cr_acerto CURSOR LOCAL FAST_FORWARD FOR SELECT CODFIL, CODITPROD, QTDE FROM @acerto ORDER BY CODFIL, CODITPROD;
OPEN cr_acerto;
FETCH NEXT FROM cr_acerto INTO @codfil, @coditprod, @qt;
WHILE @@FETCH_STATUS = 0
BEGIN
    SELECT @fisico = FISICO, @resfis = RESFIS FROM CAD_PRODLOC WHERE CODFIL = @codfil AND TPDEPOS = 'L' AND CODITPROD = @coditprod;

    IF @@ROWCOUNT = 1
    BEGIN
        EXEC SPU_PROLOCI 1, @codfil, 'L', @coditprod, 0, @qt, 0, 0, 0, 0, 0, 0, 0, NULL, 0, NULL, NULL, NULL, NULL, 0, 0, 0, 0, 0;

        INSERT INTO MOV_EXTRATOPROD (CODFIL, NUMPED, NUMNOTA, DATAHORAID, TPNOTA, TIPOMOV, MODULO, CODITPROD, FISICO, RESFIS, ENCOMENDA, FUTURO, LOGICO, TECNICO, TRANSITO, CONSIGNACAO, MOSTRUARIO, QTDEATUALIZADO, CAMPOSATUALIZADO, FLERRO, FISICOPOS, RESFISPOS, ENCOMENDAPOS, FUTUROPOS, LOGICOPOS, TECNICOPOS, TRANSITOPOS, CONSIGNACAOPOS, MOSTRUARIOPOS, CODFILLOG, DTPROC, ROTINA, COMANDOSQL, IDENTPROC)
        VALUES (@codfil, 999999, 0, GETDATE(), 0, 'S', 3, @coditprod, @fisico, @resfis, 0, 0, 0, 0, 0, 0, 0, @qt, 'RESFIS;', 'N', @fisico, @resfis + @qt, 0, 0, 0, 0, 0, 0, 0, @codfil, GETDATE(),
                'ACERTO RESFIS SCRIPT 55',
                '{CALL SPU_PROLOCI(1, ' + CONVERT(varchar, @codfil) + ', L, ' + CONVERT(varchar, @coditprod) + ', 0, ' + CONVERT(varchar, @qt) + ', 0, 0, 0, 0, 0, 0, 0, NULL , 0, NULL , NULL , NULL , NULL , 0, 0, 0, 0, 0)}',
                'INTEGRADOR FIKON;SCRIPT 55;RESFIS TIRADO PELOS CUPONS FIKON');
    END

    FETCH NEXT FROM cr_acerto INTO @codfil, @coditprod, @qt;
END
CLOSE cr_acerto;
DEALLOCATE cr_acerto;

COMMIT;
PRINT 'Acerto do RESFIS gravado.';
GO

/* ===================== 4. Conferência ===================== */
SELECT x.CODFIL, COUNT(*) AS PRODUTOS_ACERTADOS, SUM(x.RESFISPOS - x.RESFIS) AS DEVOLVIDO,
       SUM(CASE WHEN p.RESFIS < 0 THEN 1 ELSE 0 END) AS AINDA_NEGATIVOS
  FROM MOV_EXTRATOPROD x WITH (NOLOCK)
  JOIN CAD_PRODLOC p WITH (NOLOCK) ON p.CODFIL = x.CODFIL AND p.TPDEPOS = 'L' AND p.CODITPROD = x.CODITPROD
 WHERE x.NUMPED = 999999 AND x.ROTINA = 'ACERTO RESFIS SCRIPT 55'
 GROUP BY x.CODFIL;

-- Negativos que sobram por filial: devem ser só os de origem do próprio Gemco (filial 15: 11 produtos).
SELECT CODFIL, COUNT(*) AS PRODUTOS_RESFIS_NEGATIVO, SUM(RESFIS) AS SOMA
  FROM CAD_PRODLOC WITH (NOLOCK)
 WHERE RESFIS < 0
 GROUP BY CODFIL
 ORDER BY CODFIL;
GO
SET NOEXEC OFF;
GO
