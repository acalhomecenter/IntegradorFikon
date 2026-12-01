/* =====================================================================================================
   Script 48 (27/11/2026) - Cria o pedido de transferência que falta para uma nota de saída de transferência

   Caso: nota 151349 (filial 15 -> 7, tipo 144, 30/10/2026, "PARA OUTLET") foi emitida no Gemco com o
   NUMPEDVEN 14102550, que é de uma VENDA da filial 150 (tipo 251, cancelada). Não existe pedido de
   transferência para ela, e o relatório "Consulta Transferências sem Entradas"
   (SP_CONSULTA_TRANSFERENCIAS_SEMENTRADA), que parte do pedido, não a mostra.

   O que faz (a venda da filial 150 NÃO é alterada):
     cria MOV_PEDIDO + MOV_ITPED na filial de origem da nota (CODFIL/FILORIG = filial da nota, TIPOPED 2),
     com o mesmo NUMPEDVEN gravado na nota, já faturado (STATUS 6, FLLIBFAT 'S'), com os dados da
     MOV_SAIDA / MOV_ITSAIDA: destino, data, tipo de nota, valores, itens e quantidades.
     A chave do pedido é CODFIL + TIPOPED + NUMPEDVEN, então não colide com a venda da filial 150.
   Mesmo padrão de colunas da SP_FIKON_INTEGRA_TRANSFERENCIA_MOV_SAIDA / _MOV_ITSAIDA (em produção).
   Triggers: com FLLIBFAT 'S' e sem encomenda, a MOV_ITPED_TR_INS não mexe em reserva/estoque;
   a MOV_PEDIDO_TR_INS cria a MOV_PEDIDO_COMPL (normal).

   Serve para qualquer nota de transferência nessa situação: troque os parâmetros.
   @APLICAR = 0 mostra o resultado e desfaz (ROLLBACK). Rode com 0, confira, depois com 1.
   ===================================================================================================== */

USE [dbgemco]
GO

SET XACT_ABORT ON;
SET NOCOUNT ON;

DECLARE @APLICAR bit = 0;

/* ---- Nota de saída de transferência ---- */
DECLARE @codfil  numeric(5,0) = 15;
DECLARE @tpnota  numeric(3,0) = 144;
DECLARE @numnota numeric(9,0) = 151349;
DECLARE @serie   varchar(3)   = '1';

DECLARE @numpedven numeric(12,0), @codfil_dest numeric(5,0), @dtnota datetime, @local numeric(2,0),
        @vltotal numeric(15,2), @hrhora datetime, @coduser numeric(6,0), @obs varchar(250), @praca numeric(5,0),
        @status_nota numeric(1,0), @msg varchar(400);

SELECT @numpedven = s.NUMPEDVEN, @codfil_dest = s.CODCLI, @dtnota = s.DTNOTA, @local = s.LOCAL,
       @vltotal = s.VLTOTAL, @hrhora = s.HRHORA, @coduser = s.CODUSER, @obs = s.OBS, @status_nota = s.STATUS
  FROM dbo.MOV_SAIDA s
 WHERE s.CODFIL = @codfil AND s.TPNOTA = @tpnota AND s.NUMNOTA = @numnota AND s.SERIE = @serie;

IF @numpedven IS NULL
    THROW 50148, 'Nota de saída não encontrada (ou sem NUMPEDVEN).', 1;
IF @status_nota = 9
    THROW 50148, 'Nota de saída cancelada: não cria pedido.', 1;
IF NOT EXISTS (SELECT 1 FROM dbo.CAD_FILIAL f WHERE f.CODFIL = @codfil_dest)
    THROW 50148, 'Destino da nota (CODCLI) não é uma filial.', 1;
-- O pedido nativo de transferência pode estar na filial de origem ou na de destino (FILORIG = origem):
-- se já existe um que casa com a nota (mesmo número, tipo de nota e origem), não há o que criar.
IF EXISTS (SELECT 1 FROM dbo.MOV_PEDIDO p
            WHERE p.NUMPEDVEN = @numpedven AND p.TPNOTA = @tpnota AND p.FILORIG = @codfil)
BEGIN
    SET @msg = 'Já existe pedido de transferência ' + CONVERT(varchar(12), @numpedven) + ' com origem na filial ' +
               CONVERT(varchar(5), @codfil) + ' e tipo ' + CONVERT(varchar(3), @tpnota) + '. Nada a fazer.';
    THROW 50148, @msg, 1;
END
IF EXISTS (SELECT 1 FROM dbo.MOV_PEDIDO p WHERE p.CODFIL = @codfil AND p.TIPOPED = 2 AND p.NUMPEDVEN = @numpedven)
BEGIN
    SET @msg = 'Já existe outro pedido ' + CONVERT(varchar(12), @numpedven) + ' na filial ' + CONVERT(varchar(5), @codfil) +
               ' (TIPOPED 2): conferir à mão.';
    THROW 50148, @msg, 1;
END
IF NOT EXISTS (SELECT 1 FROM dbo.MOV_ITSAIDA i WHERE i.CODFIL = @codfil AND i.TPNOTA = @tpnota AND i.NUMNOTA = @numnota AND i.SERIE = @serie)
    THROW 50148, 'Nota sem itens na MOV_ITSAIDA.', 1;

SELECT @praca = f.PRACA FROM dbo.CAD_FILIAL f WHERE f.CODFIL = @codfil_dest;

-- O que existe hoje com esse número de pedido (para conferência)
SELECT 'ANTES' AS momento, p.CODFIL, p.TIPOPED, p.NUMPEDVEN, p.FILORIG, p.CODCLI, p.TPNOTA, p.STATUS, p.DTPEDIDO
  FROM dbo.MOV_PEDIDO p WHERE p.NUMPEDVEN = @numpedven;

BEGIN TRAN;

INSERT INTO dbo.MOV_PEDIDO (
    CODFIL, TIPOPED, NUMPEDVEN, TPPED, FILORIG, LOCAL, CODCLI, DTPEDIDO, DTENTREGA, PRACA,
    VLMERCAD, VLTOTAL, VLVDVISTA, VLTOTITEMACUM, SITCARGA, STATUS, TPNOTA, HRPEDIDO, TPFRETE,
    FLLIBFAT, DTLIBFAT, CODUSER, OBS, TPCONTRATO, SERIECONTRAFIN, REGRACREDITSCORE, IDENTPROC,
    CODFILTRANSFFAT, FLFATPARCIAL, TPPGTO, FLGERACRED,
    ENDCOB, ENDENT, ENDFAT, CODTRANSP, VLDESCONTO, VLFRETE, VLENTRADA, VLDESPACES, VLOUTDESP, VLDESPFIN,
    VLSEGURO, FLSEGURO, INTEGRACRC
) VALUES (
    @codfil, 2, @numpedven, 'E', @codfil, @local, @codfil_dest, @dtnota, @dtnota, @praca,
    @vltotal, @vltotal, @vltotal, @vltotal, 3, 6, @tpnota, CONVERT(datetime, CONVERT(varchar(8), @hrhora, 108), 108), 3,
    'S', @dtnota, @coduser, LEFT(ISNULL(@obs, ''), 250), 'C', '0', '0',
    LEFT('SCRIPT 48 - PEDIDO DA NOTA ' + CONVERT(varchar(9), @numnota) + '/' + @serie + ' FILIAL ' + CONVERT(varchar(5), @codfil), 250),
    @codfil, 'S', 1, 'N',
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 'N', 'N'
);

INSERT INTO dbo.MOV_ITPED (
    CODFIL, TIPOPED, NUMPEDVEN, CODITPROD, ITEM, CODCLI, QTCOMP, PRECOUNIT, PRECOORIG,
    ALIQICM, ALIQICMSUB, ALIQICMSUBUF, CTF, LOCAL, TPDEPOS, FILORIG, CUBAGEM, UNEMBAL, PESO, PESOLIQ,
    STATUS, TPNOTA, NUMNOTA, DTNOTA, DTPEDIDO, DTENTREGA, CMUP, CUE, CODSITPROD, QTEMB, VLTOTITEM,
    QTORIG, QTLIB, QTEMITIDO, QTFAT, FLLOTEVENCTO, FLLIBFAT, TPPED, CODBARRA, FLATUTRAN, CONVERSAO,
    DTDAV, HRDAV, FLENTPARC, FLSEPARARETDEP, FLPEDVENENDER,
    CODEMBAL, ALIQICMRED, BLOCO, DPI, QTRESERV, ORIGEM, QTEMBPAD, FLVDANTEC, VLDESCITEM, VLDESCITEMRAT,
    QTVOLUME, CMUPI, VLBASEICMS, VLBASEICMSSUB, VLICM, VLICMRET, VLOUTRAS, VLIPI, PORCIPI, FLPREINDIG,
    FLALTDAV, QTRESLIB, QTENCOMENDA, VLFRETE, VLDESPACES, VLOUTDESP, VLSEGURO, VLDESPFIN
)
SELECT
    @codfil, 2, @numpedven, i.CODITPROD, i.ITEM, @codfil_dest, i.QTCOMP, i.PRECOUNIT, ISNULL(i.PRECOORIG, i.PRECOUNIT),
    i.ALIQICM, i.ALIQICMSUB, i.ALIQICMSUBUF, i.CTF, i.LOCAL, i.TPDEPOS, @codfil, 0, i.UNEMBAL, 0, 0,  -- PESO 0: a trigger preenche pela CAD_PROD
    6, @tpnota, @numnota, @dtnota, @dtnota, @dtnota, i.CMUP, i.CUE, i.CODSITPROD, ISNULL(i.QTEMB, 1), i.VLTOTITEM,
    i.QTCOMP, 0, i.QTCOMP, i.QTCOMP, ISNULL(i.FLLOTEVENCTO, 'N'), 'S', 'E', i.CODBARRA, 'S', ISNULL(i.CONVERSAO, 1),
    '18991230', '19000101', 'N', 'N', 'N',
    ISNULL(i.CODEMBAL, 0), ISNULL(i.ALIQICMRED, 0), 0, 0, 0, 0, 0, 'N', 0, 0,
    0, ISNULL(i.CMUPI, 0), 0, 0, 0, 0, 0, 0, 0, 'N',
    'N', 0, 0, 0, 0, 0, 0, 0
  FROM dbo.MOV_ITSAIDA i
 WHERE i.CODFIL = @codfil AND i.TPNOTA = @tpnota AND i.NUMNOTA = @numnota AND i.SERIE = @serie;

-- Conferência: pedido criado e a nota passando na regra do relatório
SELECT 'DEPOIS' AS momento, p.CODFIL, p.TIPOPED, p.NUMPEDVEN, p.FILORIG, p.CODCLI, p.TPNOTA, p.STATUS, p.DTPEDIDO, p.VLTOTAL,
       (SELECT COUNT(*) FROM dbo.MOV_ITPED it WHERE it.CODFIL = p.CODFIL AND it.TIPOPED = p.TIPOPED AND it.NUMPEDVEN = p.NUMPEDVEN) AS itens
  FROM dbo.MOV_PEDIDO p WHERE p.CODFIL = @codfil AND p.TIPOPED = 2 AND p.NUMPEDVEN = @numpedven;

SELECT ped.numpedven AS Pedido, CONVERT(varchar, ped.dtpedido, 103) AS Dataped, sai.numnota AS Saida,
       CONVERT(varchar, sai.dtnota, 103) AS Datasai, sai.vltotal AS ValorNota
  FROM dbo.mov_pedido ped
  JOIN dbo.mov_saida sai ON sai.numpedven = ped.numpedven AND sai.tpnota = ped.tpnota AND sai.codfil = ped.filorig
 WHERE ped.CODFIL = @codfil AND ped.TIPOPED = 2 AND ped.numpedven = @numpedven
   AND ped.status IN (6, 8) AND sai.status <> 9 AND ped.tpnota IN (55, 144, 420, 519);

IF @APLICAR = 1
BEGIN
    COMMIT;
    PRINT 'Pedido criado (COMMIT).';
END
ELSE
BEGIN
    ROLLBACK;
    PRINT 'Simulação: nada gravado (ROLLBACK). Troque @APLICAR para 1 para gravar.';
END
GO
