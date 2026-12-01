/* =====================================================================================================
   Script 46 (26/11/2026) - Código do caixa FIKON na FIKON_CAD_CAIXA (DADOS, por loja)
   Depende do script 44 (colunas CODIGO_FIKON / CAIXA_FIKON na FIKON_CAD_CAIXA).

   A FIKON_CAD_CAIXA já diz, por filial e série NFC-e, qual caixa e operador do Gemco recebem o cupom. Aqui só se
   informa qual caixa da FIKON emite cada série; a integração de caixa (sangria, fundo de troco, sobra, falta)
   usa esse mesmo cadastro. Nada é criado: a série precisa já estar na FIKON_CAD_CAIXA com caixa e operador.

   Como usar: preencha a lista @caixas com a(s) loja(s) que vão entrar e rode. Pode rodar de novo.
     CODFIL       = filial do Gemco
     SERIE        = série NFC-e da linha da FIKON_CAD_CAIXA
     CODIGO_FIKON = código do caixa (disponível) na FIKON, como aparece no cadastro de caixas da Frente de Loja
     CAIXA_FIKON  = chave do disponível na FIKON (opcional; com ela o de-para não depende do código)

   Opcional: para uma loja usar evento/forma diferente do padrão, inclua uma linha dela em
   FIKON_CAIXA_PARAMETRO (bloco comentado no fim). Sem linha própria, vale o padrão (CODFIL 0).
   ===================================================================================================== */

USE [dbgemco]
GO

SET XACT_ABORT ON;

DECLARE @caixas TABLE (CODFIL int NOT NULL, SERIE varchar(3) NOT NULL, CODIGO_FIKON varchar(30) NOT NULL,
                       CAIXA_FIKON numeric(15,0) NULL);

/* ---- PREENCHER: séries de cada loja e o caixa da FIKON que emite cada uma --------------------------- */
INSERT INTO @caixas (CODFIL, SERIE, CODIGO_FIKON, CAIXA_FIKON) VALUES
    -- Loja 15 (piloto): CX 01 DM emite a série U05 e CX 02 DM a série U06. CONFIRMAR.
    (15, 'U05', 'CX 01 DM', NULL),
    (15, 'U06', 'CX 02 DM', NULL);
/* ---------------------------------------------------------------------------------------------------- */

-- Validações: filial vinculada à FIKON e série cadastrada na FIKON_CAD_CAIXA com caixa e operador
SELECT c.*, 'filial sem vínculo em FIKON_VINCULO_FILIAL' AS PROBLEMA
  FROM @caixas c WHERE NOT EXISTS (SELECT 1 FROM dbo.FIKON_VINCULO_FILIAL v WHERE v.filial_genco = c.CODFIL)
UNION ALL
SELECT c.*, 'série não cadastrada na FIKON_CAD_CAIXA (ou sem caixa/operador)'
  FROM @caixas c WHERE NOT EXISTS (SELECT 1 FROM dbo.FIKON_CAD_CAIXA d
                                    WHERE d.CODFIL = c.CODFIL AND d.SERIE = c.SERIE AND d.CAIXA IS NOT NULL AND d.CODOPER IS NOT NULL)
UNION ALL
-- o mesmo caixa da FIKON em séries de caixas/operadores diferentes do Gemco deixaria o de-para ambíguo
SELECT c.*, 'caixa FIKON ligado a mais de um caixa/operador do Gemco'
  FROM @caixas c
 WHERE (SELECT COUNT(*) FROM (SELECT DISTINCT d.CAIXA, d.CODOPER
                                FROM @caixas c2 JOIN dbo.FIKON_CAD_CAIXA d ON d.CODFIL = c2.CODFIL AND d.SERIE = c2.SERIE
                               WHERE c2.CODFIL = c.CODFIL AND c2.CODIGO_FIKON = c.CODIGO_FIKON) x) > 1;

IF @@ROWCOUNT > 0
    THROW 50190, 'Código do caixa FIKON não aplicado: corrija os problemas listados acima.', 1;

BEGIN TRAN;

UPDATE d SET d.CODIGO_FIKON = c.CODIGO_FIKON,
             d.CAIXA_FIKON  = ISNULL(c.CAIXA_FIKON, d.CAIXA_FIKON)
  FROM dbo.FIKON_CAD_CAIXA d
  JOIN @caixas c ON c.CODFIL = d.CODFIL AND c.SERIE = d.SERIE;

COMMIT;

SELECT d.*, v.filial_fikon AS ESTABELECIMENTO_FIKON
  FROM dbo.FIKON_CAD_CAIXA d
  LEFT JOIN dbo.FIKON_VINCULO_FILIAL v ON v.filial_genco = d.CODFIL
 ORDER BY d.CODFIL, d.SERIE;
GO

/* ---- Opcional: parâmetros próprios de uma loja (sobrepõem o padrão CODFIL 0) ----------------------
INSERT INTO dbo.FIKON_CAIXA_PARAMETRO
    (CODFIL, CODEVE_SANGRIA, CODEVE_SOBRA, CODEVE_QUEBRA, FORMA_DINHEIRO, STATUS_LANCAMENTO, TIPOPED_SOBRA, SERIE_SOBRA)
SELECT <CODFIL>, CODEVE_SANGRIA, CODEVE_SOBRA, CODEVE_QUEBRA, FORMA_DINHEIRO, STATUS_LANCAMENTO, TIPOPED_SOBRA, SERIE_SOBRA
  FROM dbo.FIKON_CAIXA_PARAMETRO WHERE CODFIL = 0;   -- depois ajuste só a coluna que muda
---------------------------------------------------------------------------------------------------- */
