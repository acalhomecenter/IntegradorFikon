/* =====================================================================================================
 * 57 - Reenvia para a FIKON os cadastros de produto (FIKON_CAD_PROD tipo 'I') que ficaram com erro.
 * Base: dbgemco PRODUÇÃO. Preparado em 10/12/2026.
 *
 * O IntegradorFikon só envia o que está com STATUS = 'P' (SP_FIKON_INSERT_PRODUTOS) e marca 'E' quando a
 * FIKON recusa; não tenta de novo sozinho. Estes 10 produtos nunca chegaram à FIKON (o código não existe
 * no RECURSO da ACAL, conferido em 10/12):
 *   - 9 recusados com "Não foi possível sincronizar o cache... Reenvie o produto em instantes" (a própria
 *     trava contra duplicidade do AcalRecursoService; basta reenviar);
 *   - 1 (1021356) com "O tipo de código Código de Barras não existe", de 25/11 (o serviço já trata o tipo).
 * Reenviar não duplica: se o código já existir na FIKON, o serviço atualiza em vez de criar.
 *
 * FICAM DE FORA (voltariam a falhar até a classe existir na FIKON / no de-para de classes):
 *   323945 (80776, 1021097, ELETRO GELADEIRAS), 326384 (80846, 1021912, ELETRO ADEGA),
 *   326404 (80848, 1021936, ELETRO REFRIGERADORES).
 *
 * Seguro para rodar mais de uma vez: só mexe em linha que ainda está 'E', tipo 'I', e sem outra linha
 * 'P' ou 'R' de cadastro do mesmo produto. Guarda cópia em BKP57_FIKON_CAD_PROD.
 * ===================================================================================================== */
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @ids TABLE (ID int PRIMARY KEY, CODPROD numeric(18, 0), CODIGO varchar(20));
INSERT INTO @ids (ID, CODPROD, CODIGO) VALUES
    (325163, 44409, '603355'),
    (325164, 31307, '458115'),
    (325169, 20427, '336581'),
    (325176, 44115, '600163'),
    (325195, 80798, '1021356'),
    (325241, 80802, '1021400'),
    (326333, 80834, '1021776'),
    (326336, 80835, '1021783'),
    (326349, 80836, '1021790'),
    (328860, 80868, '1022193');

/* 1) Situação antes: o que vai ser reenviado e se a SP_FIKON_INSERT_PRODUTOS vai pegar o produto
      (ela exige preço na filial 8, embalagem 0, situação diferente de FL/IC e linha fora de 16/39/42/50). */
SELECT  i.ID, i.CODPROD, i.CODIGO, f.TIPO, f.STATUS, f.DTINCLUSAO, f.DTINTEGRACAO,
        CASE WHEN f.ID IS NULL THEN 'ID não encontrado'
             WHEN f.TIPO <> 'I' OR f.STATUS <> 'E' THEN 'Não está I/E: não mexe'
             WHEN EXISTS (SELECT 1 FROM FIKON_CAD_PROD o WHERE o.CODPROD = f.CODPROD AND o.TIPO = 'I'
                          AND o.STATUS IN ('P', 'R') AND o.ID <> f.ID) THEN 'Já tem outro cadastro P/R: não mexe'
             ELSE 'Vai para P' END AS ACAO,
        CASE WHEN EXISTS (SELECT 1
                          FROM CAD_ITPROD itp
                          JOIN CAD_PRECO pco ON pco.CODITPROD = itp.CODITPROD AND pco.CODFIL = 8
                                            AND pco.CODEMBAL = 0 AND pco.CODSITPROD NOT IN ('FL', 'IC')
                          JOIN CAD_EMBAL emb ON emb.CODPROD = itp.CODPROD AND emb.CODEMBAL = 0
                          WHERE itp.CODPROD = i.CODPROD AND itp.CODLINHA NOT IN (16, 39, 42, 50))
             THEN 'S' ELSE 'N - a SP não vai enviar, conferir cadastro no Gemco' END AS SP_VAI_ENVIAR
FROM @ids i
LEFT JOIN FIKON_CAD_PROD f ON f.ID = i.ID
ORDER BY i.ID;

/* 2) Backup e reenvio */
IF OBJECT_ID('dbo.BKP57_FIKON_CAD_PROD') IS NULL
    SELECT f.*, GETDATE() AS DT_BKP INTO dbo.BKP57_FIKON_CAD_PROD
    FROM FIKON_CAD_PROD f WHERE f.ID IN (SELECT ID FROM @ids);

BEGIN TRANSACTION;

UPDATE f
   SET f.STATUS = 'P',
       f.DTINTEGRACAO = NULL
  FROM FIKON_CAD_PROD f
  JOIN @ids i ON i.ID = f.ID
 WHERE f.TIPO = 'I'
   AND f.STATUS = 'E'
   AND NOT EXISTS (SELECT 1 FROM FIKON_CAD_PROD o WHERE o.CODPROD = f.CODPROD AND o.TIPO = 'I'
                   AND o.STATUS IN ('P', 'R') AND o.ID <> f.ID);

DECLARE @reenviados int = @@ROWCOUNT;
PRINT 'Cadastros reenviados (E -> P): ' + CAST(@reenviados AS varchar(10));

COMMIT TRANSACTION;

/* 3) Situação depois */
SELECT f.ID, f.CODPROD, f.TIPO, f.STATUS, f.DTINCLUSAO, f.DTINTEGRACAO
FROM FIKON_CAD_PROD f
WHERE f.ID IN (SELECT ID FROM @ids)
ORDER BY f.ID;

/* Depois do próximo ciclo do IntegradorFikon (cadastro de produto), conferir:
   SELECT ID, CODPROD, STATUS, DTINTEGRACAO, RETORNO FROM FIKON_CAD_PROD
    WHERE ID IN (325163,325164,325169,325176,325195,325241,326333,326336,326349,328860);
   O esperado é STATUS 'R' com o retorno da FIKON. Se algum voltar para 'E', o motivo está em
   FIKON_LOG_INTEGRADOR (MODULO = 'PRODUTO', CODPROD = <codprod>). */
