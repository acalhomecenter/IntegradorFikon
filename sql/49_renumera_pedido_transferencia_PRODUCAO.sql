/* =====================================================================================================
   Script 49 (27/11/2026) - Renumera o pedido de uma transferência que ficou com número repetido

   Caso: a nota de transferência 151349 (filial 15 -> 7, tipo 144, série 1) usa o NUMPEDVEN 14102550, o mesmo
   de uma VENDA cancelada da filial 150 (que tem título de cobrança e lançamento de caixa, por isso não é ela
   que muda). O pedido de transferência 15/2/14102550 foi criado pelo script 48.
   Este script passa a transferência para o número 14102551 (livre): pedido (MOV_PEDIDO, MOV_PEDIDO_COMPL,
   MOV_ITPED da filial de origem, TIPOPED 2) e nota (MOV_SAIDA, MOV_ITSAIDA, só o campo NUMPEDVEN).
   A venda da filial 150 não é tocada.

   Como: MOV_ITPED tem FK para MOV_PEDIDO (sem cascata), então cria o cabeçalho com o número novo (cópia de
   todas as colunas), move itens e complemento, apaga o cabeçalho antigo e troca o número na nota.
   As triggers de MOV_PEDIDO, MOV_ITPED, MOV_SAIDA e MOV_ITSAIDA (EAI, réplica NF-e, reserva) ficam
   desligadas só dentro da transação: a troca é só de número, sem efeito de estoque ou fiscal.

   Serve para outro caso igual: troque os parâmetros. @APLICAR = 0 mostra o resultado e desfaz.
   ===================================================================================================== */

USE [dbgemco]
GO

SET XACT_ABORT ON;
SET NOCOUNT ON;
-- DISABLE TRIGGER pede trava exclusiva de esquema nas tabelas. Em horário de movimento ela fica na fila atrás
-- de quem está lendo MOV_PEDIDO/MOV_SAIDA e, enquanto espera, segura todo mundo que chega depois (o banco "trava").
-- Com LOCK_TIMEOUT o script desiste em 5 s (erro 1222) e desfaz tudo, em vez de travar. Rodar fora do horário de loja.
SET LOCK_TIMEOUT 5000;

DECLARE @APLICAR bit = 0;

/* ---- Nota de transferência e números ---- */
DECLARE @codfil   numeric(5,0)  = 15;
DECLARE @tpnota   numeric(3,0)  = 144;
DECLARE @numnota  numeric(9,0)  = 151349;
DECLARE @serie    varchar(3)    = '1';
DECLARE @novo     numeric(12,0) = 14102551;

DECLARE @atual numeric(12,0), @msg varchar(400), @cols nvarchar(max), @sel nvarchar(max), @sql nvarchar(max);

SELECT @atual = s.NUMPEDVEN FROM dbo.MOV_SAIDA s
 WHERE s.CODFIL = @codfil AND s.TPNOTA = @tpnota AND s.NUMNOTA = @numnota AND s.SERIE = @serie;

IF @atual IS NULL
    THROW 50149, 'Nota de transferência não encontrada.', 1;
IF @atual = @novo
    THROW 50149, 'A nota já está com o número novo. Nada a fazer.', 1;
IF NOT EXISTS (SELECT 1 FROM dbo.MOV_PEDIDO p WHERE p.CODFIL = @codfil AND p.TIPOPED = 2 AND p.NUMPEDVEN = @atual
                                                AND p.TPNOTA = @tpnota AND p.FILORIG = @codfil)
    THROW 50149, 'Pedido de transferência da nota (filial de origem, TIPOPED 2) não encontrado.', 1;

-- número novo precisa estar livre
IF EXISTS (SELECT 1 FROM dbo.MOV_PEDIDO WHERE NUMPEDVEN = @novo OR NUMPEDPRINC = @novo)
   OR EXISTS (SELECT 1 FROM dbo.MOV_ITPED WHERE NUMPEDVEN = @novo)
   OR EXISTS (SELECT 1 FROM dbo.MOV_PEDIDO_COMPL WHERE NUMPEDVEN = @novo)
   OR EXISTS (SELECT 1 FROM dbo.MOV_SAIDA WHERE NUMPEDVEN = @novo)
   OR EXISTS (SELECT 1 FROM dbo.MOV_ITSAIDA WHERE NUMPEDVEN = @novo)
   OR EXISTS (SELECT 1 FROM dbo.CXA_LANCTO WHERE NUMPED = @novo)
   OR EXISTS (SELECT 1 FROM dbo.CRC_TITULO WHERE NUMPED = @novo)   -- NUMPED tem índice; NUMPEDPRINC não (varredura lenta)
BEGIN
    SET @msg = 'O número ' + CONVERT(varchar(12), @novo) + ' não está livre.';
    THROW 50149, @msg, 1;
END

SELECT 'ANTES' AS momento, p.CODFIL, p.TIPOPED, p.NUMPEDVEN, p.FILORIG, p.CODCLI, p.TPNOTA, p.STATUS
  FROM dbo.MOV_PEDIDO p WHERE p.NUMPEDVEN IN (@atual, @novo);

-- lista de colunas da MOV_PEDIDO (cópia completa do cabeçalho, trocando só NUMPEDVEN)
SELECT @cols = STUFF((SELECT ', ' + QUOTENAME(c.name)
                        FROM sys.columns c
                       WHERE c.object_id = OBJECT_ID('dbo.MOV_PEDIDO') AND c.is_computed = 0 AND c.is_identity = 0
                         AND TYPE_NAME(c.system_type_id) NOT IN ('timestamp', 'rowversion')
                       ORDER BY c.column_id FOR XML PATH('')), 1, 2, '');
SELECT @sel = STUFF((SELECT ', ' + CASE WHEN c.name = 'NUMPEDVEN' THEN '@novo' ELSE QUOTENAME(c.name) END
                       FROM sys.columns c
                      WHERE c.object_id = OBJECT_ID('dbo.MOV_PEDIDO') AND c.is_computed = 0 AND c.is_identity = 0
                        AND TYPE_NAME(c.system_type_id) NOT IN ('timestamp', 'rowversion')
                      ORDER BY c.column_id FOR XML PATH('')), 1, 2, '');
SET @sql = N'INSERT INTO dbo.MOV_PEDIDO (' + @cols + N') SELECT ' + @sel +
           N' FROM dbo.MOV_PEDIDO WHERE CODFIL = @codfil AND TIPOPED = 2 AND NUMPEDVEN = @atual;';

BEGIN TRAN;

DISABLE TRIGGER ALL ON dbo.MOV_PEDIDO;
DISABLE TRIGGER ALL ON dbo.MOV_ITPED;
DISABLE TRIGGER ALL ON dbo.MOV_SAIDA;
DISABLE TRIGGER ALL ON dbo.MOV_ITSAIDA;

-- 1) cabeçalho com o número novo
EXEC sp_executesql @sql, N'@novo numeric(12,0), @codfil numeric(5,0), @atual numeric(12,0)', @novo, @codfil, @atual;

-- 2) itens e complemento para o número novo
UPDATE dbo.MOV_ITPED SET NUMPEDVEN = @novo
 WHERE CODFIL = @codfil AND TIPOPED = 2 AND NUMPEDVEN = @atual;
UPDATE dbo.MOV_PEDIDO_COMPL SET NUMPEDVEN = @novo
 WHERE CODFIL = @codfil AND TIPOPED = 2 AND NUMPEDVEN = @atual;

-- 3) cabeçalho antigo (só o da transferência; a venda da filial 150 tem outra CODFIL/TIPOPED)
DELETE FROM dbo.MOV_PEDIDO WHERE CODFIL = @codfil AND TIPOPED = 2 AND NUMPEDVEN = @atual;

-- 4) nota de transferência
UPDATE dbo.MOV_SAIDA SET NUMPEDVEN = @novo
 WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND NUMNOTA = @numnota AND SERIE = @serie;
UPDATE dbo.MOV_ITSAIDA SET NUMPEDVEN = @novo
 WHERE CODFIL = @codfil AND TPNOTA = @tpnota AND NUMNOTA = @numnota AND SERIE = @serie;

ENABLE TRIGGER ALL ON dbo.MOV_PEDIDO;
ENABLE TRIGGER ALL ON dbo.MOV_ITPED;
ENABLE TRIGGER ALL ON dbo.MOV_SAIDA;
ENABLE TRIGGER ALL ON dbo.MOV_ITSAIDA;

-- Conferência
SELECT 'DEPOIS' AS momento, p.CODFIL, p.TIPOPED, p.NUMPEDVEN, p.FILORIG, p.CODCLI, p.TPNOTA, p.STATUS,
       (SELECT COUNT(*) FROM dbo.MOV_ITPED i WHERE i.CODFIL = p.CODFIL AND i.TIPOPED = p.TIPOPED AND i.NUMPEDVEN = p.NUMPEDVEN) AS itens,
       (SELECT COUNT(*) FROM dbo.MOV_PEDIDO_COMPL c WHERE c.CODFIL = p.CODFIL AND c.TIPOPED = p.TIPOPED AND c.NUMPEDVEN = p.NUMPEDVEN) AS compl
  FROM dbo.MOV_PEDIDO p WHERE p.NUMPEDVEN IN (@atual, @novo);

SELECT 'NOTA' AS momento, s.CODFIL, s.NUMNOTA, s.NUMPEDVEN,
       (SELECT COUNT(*) FROM dbo.MOV_ITSAIDA i WHERE i.CODFIL = s.CODFIL AND i.TPNOTA = s.TPNOTA AND i.NUMNOTA = s.NUMNOTA
                                                AND i.SERIE = s.SERIE AND i.NUMPEDVEN = @novo) AS itens_com_numero_novo
  FROM dbo.MOV_SAIDA s WHERE s.CODFIL = @codfil AND s.TPNOTA = @tpnota AND s.NUMNOTA = @numnota AND s.SERIE = @serie;

-- triggers religadas?
SELECT OBJECT_NAME(t.parent_id) tabela, SUM(CASE WHEN t.is_disabled = 1 THEN 1 ELSE 0 END) desligadas
  FROM sys.triggers t
 WHERE t.parent_id IN (OBJECT_ID('dbo.MOV_PEDIDO'), OBJECT_ID('dbo.MOV_ITPED'), OBJECT_ID('dbo.MOV_SAIDA'), OBJECT_ID('dbo.MOV_ITSAIDA'))
 GROUP BY t.parent_id;

IF @APLICAR = 1
BEGIN
    COMMIT;
    PRINT 'Renumeração gravada (COMMIT).';
END
ELSE
BEGIN
    ROLLBACK;
    PRINT 'Simulação: nada gravado (ROLLBACK). Troque @APLICAR para 1 para gravar.';
END
GO
