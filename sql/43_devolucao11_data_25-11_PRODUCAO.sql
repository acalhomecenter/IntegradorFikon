/* =====================================================================================================
   Script 43 (26/11/2026) - Devolução 11 (filial 15, série 2, cliente 406156): data da nota de 26/11 para 25/11

   A NF-e de devolução 11 foi emitida pela FIKON em 25/11, mas integrou no Gemco em 26/11 com DTNOTA e DTEMISSAO
   = 26/11 (a SP_FIKON_INTEGRA_DEVOLUCAO usava getdate(); o script 42 corrige isso para as próximas).

   A DTNOTA faz parte da chave em 4 tabelas, e só nelas há linhas desta nota (conferido em todas as tabelas do
   dbgemco com CODFIL/TPNOTA/NUMNOTA):
     ENT_NOTA (1) | ENT_ITENT (4, FK para ENT_NOTA, sem cascata) | ENT_NOTASAI (1) | ENT_ITNOTASAI (4)
   O MOV_EXTRATOPROD registra o movimento pela data/hora (DATAHORAID) e não muda. O estoque NÃO é mexido.

   Como (uma transação só, tudo ou nada; sem desligar a FK):
     1. copia o cabeçalho ENT_NOTA com DTNOTA = DTEMISSAO = 25/11 (todas as colunas, montadas pelo sys.columns);
     2. passa ENT_ITENT, ENT_NOTASAI e ENT_ITNOTASAI para 25/11;
     3. apaga o cabeçalho antigo (26/11).
   Dentro da transação ficam desligadas só as triggers que disparariam e não devem:
     ENT_NOTA_TR_INS (recalcula DTATUEST/réplica no insert), ENT_NOTA_TR_INS_EAI e ENT_NOTA_TR_DEL_EAI (EAI, hoje
     desligado na empresa), ent_itent_tr_upd (recalcula estatística de venda est_prod/est_prodven no update).
   Elas são religadas antes do COMMIT; em erro, o ROLLBACK desfaz tudo, inclusive o desligamento.
   (O DISABLE TRIGGER segura um lock de schema na ENT_NOTA/ENT_ITENT só durante a transação: milissegundos.)

   @APLICAR = 0 -> executa tudo, mostra o resultado e faz ROLLBACK (simulação). @APLICAR = 1 -> COMMIT.
   Confere as quantidades antes; se algo não bater, não altera nada. Rodar no SSMS conectado na produção.
   ===================================================================================================== */

USE [dbgemco]
GO

SET XACT_ABORT ON;
SET NOCOUNT ON;

DECLARE @APLICAR bit = 0;                       -- 0 = simulação (rollback) | 1 = grava

DECLARE @codfil int = 15, @tpnota int = 26, @codremet numeric(15,0) = 406156, @serie varchar(3) = '2',
        @numnota numeric(12,0) = 11;
DECLARE @antiga datetime = '20261126', @nova datetime = '20261125';
DECLARE @esperaItens int = 4, @esperaItNotaSai int = 4;

DECLARE @qNota int, @qJaNova int, @qIt int, @qSai int, @qItSai int, @n int;

SELECT @qNota = COUNT(*) FROM dbo.ENT_NOTA WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND CODREMET = @codremet AND SERIE = @serie AND NUMNOTA = @numnota AND DTNOTA = @antiga;
SELECT @qJaNova = COUNT(*) FROM dbo.ENT_NOTA WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND CODREMET = @codremet AND SERIE = @serie AND NUMNOTA = @numnota AND DTNOTA = @nova;
SELECT @qIt = COUNT(*) FROM dbo.ENT_ITENT WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND CODREMET = @codremet AND SERIE = @serie AND NUMNOTA = @numnota AND DTNOTA = @antiga;
SELECT @qSai = COUNT(*) FROM dbo.ENT_NOTASAI WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND CODREMET = @codremet AND SERIE = @serie AND NUMNOTA = @numnota AND DTNOTA = @antiga;
SELECT @qItSai = COUNT(*) FROM dbo.ENT_ITNOTASAI WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND CODREMET = @codremet AND SERIE = @serie AND NUMNOTA = @numnota AND DTNOTA = @antiga;

IF @qJaNova > 0
BEGIN
    RAISERROR('A nota já existe com a data nova. Nada alterado.', 16, 1);
    RETURN;
END
IF @qNota <> 1 OR @qIt <> @esperaItens OR @qSai <> 1 OR @qItSai <> @esperaItNotaSai
BEGIN
    RAISERROR('Quantidades diferentes do esperado (ENT_NOTA %d, ENT_ITENT %d, ENT_NOTASAI %d, ENT_ITNOTASAI %d). Nada alterado.', 16, 1, @qNota, @qIt, @qSai, @qItSai);
    RETURN;
END

-- INSERT do cabeçalho com todas as colunas; DTNOTA e DTEMISSAO recebem a data nova
DECLARE @cols nvarchar(max), @sel nvarchar(max), @sql nvarchar(max);
SET @cols = STUFF((SELECT N',' + QUOTENAME(c.name)
                      FROM sys.columns c
                     WHERE c.object_id = OBJECT_ID('dbo.ENT_NOTA') AND c.is_computed = 0
                     ORDER BY c.column_id
                       FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 1, N'');
SET @sel  = STUFF((SELECT N',' + CASE WHEN c.name IN ('DTNOTA', 'DTEMISSAO') THEN N'@nova' ELSE QUOTENAME(c.name) END
                      FROM sys.columns c
                     WHERE c.object_id = OBJECT_ID('dbo.ENT_NOTA') AND c.is_computed = 0
                     ORDER BY c.column_id
                       FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 1, N'');

SET @sql = N'INSERT INTO dbo.ENT_NOTA (' + @cols + N') SELECT ' + @sel +
           N' FROM dbo.ENT_NOTA WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND CODREMET = @codremet AND SERIE = @serie AND NUMNOTA = @numnota AND DTNOTA = @antiga';

BEGIN TRY
    BEGIN TRAN;

    DISABLE TRIGGER dbo.ENT_NOTA_TR_INS ON dbo.ENT_NOTA;
    DISABLE TRIGGER dbo.ENT_NOTA_TR_INS_EAI ON dbo.ENT_NOTA;
    DISABLE TRIGGER dbo.ENT_NOTA_TR_DEL_EAI ON dbo.ENT_NOTA;
    DISABLE TRIGGER dbo.ent_itent_tr_upd ON dbo.ENT_ITENT;

    -- 1. cabeçalho novo (25/11)
    EXEC sys.sp_executesql @sql,
         N'@nova datetime, @codfil int, @tpnota int, @codremet numeric(15,0), @serie varchar(3), @numnota numeric(12,0), @antiga datetime',
         @nova, @codfil, @tpnota, @codremet, @serie, @numnota, @antiga;
    IF @@ROWCOUNT <> 1 RAISERROR('ENT_NOTA: cabeçalho novo não foi inserido.', 16, 1);

    -- 2. itens e vínculos com a venda
    UPDATE dbo.ENT_ITENT SET DTNOTA = @nova
     WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND CODREMET = @codremet AND SERIE = @serie AND NUMNOTA = @numnota AND DTNOTA = @antiga;
    SET @n = @@ROWCOUNT; IF @n <> @qIt RAISERROR('ENT_ITENT: %d linha(s) alteradas, esperado %d.', 16, 1, @n, @qIt);

    UPDATE dbo.ENT_NOTASAI SET DTNOTA = @nova
     WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND CODREMET = @codremet AND SERIE = @serie AND NUMNOTA = @numnota AND DTNOTA = @antiga;
    SET @n = @@ROWCOUNT; IF @n <> @qSai RAISERROR('ENT_NOTASAI: %d linha(s) alteradas, esperado %d.', 16, 1, @n, @qSai);

    UPDATE dbo.ENT_ITNOTASAI SET DTNOTA = @nova
     WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND CODREMET = @codremet AND SERIE = @serie AND NUMNOTA = @numnota AND DTNOTA = @antiga;
    SET @n = @@ROWCOUNT; IF @n <> @qItSai RAISERROR('ENT_ITNOTASAI: %d linha(s) alteradas, esperado %d.', 16, 1, @n, @qItSai);

    -- 3. cabeçalho antigo (26/11)
    DELETE FROM dbo.ENT_NOTA
     WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND CODREMET = @codremet AND SERIE = @serie AND NUMNOTA = @numnota AND DTNOTA = @antiga;
    IF @@ROWCOUNT <> 1 RAISERROR('ENT_NOTA: cabeçalho antigo não foi apagado.', 16, 1);

    ENABLE TRIGGER dbo.ENT_NOTA_TR_INS ON dbo.ENT_NOTA;
    ENABLE TRIGGER dbo.ENT_NOTA_TR_INS_EAI ON dbo.ENT_NOTA;
    ENABLE TRIGGER dbo.ENT_NOTA_TR_DEL_EAI ON dbo.ENT_NOTA;
    ENABLE TRIGGER dbo.ent_itent_tr_upd ON dbo.ENT_ITENT;

    -- conferência
    SELECT 'ENT_NOTA' AS tabela, DTNOTA, COUNT(*) AS linhas FROM dbo.ENT_NOTA WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND CODREMET = @codremet AND SERIE = @serie AND NUMNOTA = @numnota GROUP BY DTNOTA
    UNION ALL SELECT 'ENT_ITENT', DTNOTA, COUNT(*) FROM dbo.ENT_ITENT WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND CODREMET = @codremet AND SERIE = @serie AND NUMNOTA = @numnota GROUP BY DTNOTA
    UNION ALL SELECT 'ENT_NOTASAI', DTNOTA, COUNT(*) FROM dbo.ENT_NOTASAI WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND CODREMET = @codremet AND SERIE = @serie AND NUMNOTA = @numnota GROUP BY DTNOTA
    UNION ALL SELECT 'ENT_ITNOTASAI', DTNOTA, COUNT(*) FROM dbo.ENT_ITNOTASAI WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND CODREMET = @codremet AND SERIE = @serie AND NUMNOTA = @numnota GROUP BY DTNOTA;

    SELECT CODFIL, TPNOTA, SERIE, NUMNOTA, DTNOTA, DTEMISSAO, DTATUEST, VLTOTAL, STATUS, CHAVENFE
      FROM dbo.ENT_NOTA WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND CODREMET = @codremet AND SERIE = @serie AND NUMNOTA = @numnota;

    SELECT t.name AS trigger_name, t.is_disabled
      FROM sys.triggers t WHERE t.name IN ('ENT_NOTA_TR_INS', 'ENT_NOTA_TR_INS_EAI', 'ENT_NOTA_TR_DEL_EAI', 'ent_itent_tr_upd');

    IF @APLICAR = 1
    BEGIN
        COMMIT;
        PRINT 'Devolução 11 passada para 25/11 (gravado).';
    END
    ELSE
    BEGIN
        ROLLBACK;
        PRINT 'SIMULAÇÃO: tudo desfeito. Para gravar, rode de novo com @APLICAR = 1.';
    END
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    THROW;
END CATCH
GO
