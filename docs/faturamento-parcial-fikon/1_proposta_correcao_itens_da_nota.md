# Pedido faturado em parte na FIKON entra inteiro no Gemco — onde está e como corrigir

## Caso (17/12/2026)
Pedido Gemco **14442620** (filial 9, 2 itens, R$ 538,47) → pedido FIKON **2417560**.
Na FIKON o PDVGM04 emitiu a **NF-e 22/2** só com o **item 2** (produto 75960, 3 un., R$ 38,97). O item 1 (54298, 15 un.,
R$ 499,50) não foi baixado. No Gemco a nota 22/2 entrou com **os dois itens** e o pedido ficou STATUS 6.

## Onde acontece
1. **IntegradorFikon** — `FikonRepositorio.ProcessarConsultaFaturamentoPedidoAsync` lê na FIKON, por produto, as notas
   (`produtos[].faturamentos[]`), mas chama a gravação só com o número/série/chave da nota:
   `ExecutarIntegracaoMovSaida(pedidoGemco, numeroNota, serie, chave, dataHora)` → `SP_FIKON_INTEGRA_MOV_SAIDA`.
   A informação de **quais produtos estão nessa nota** se perde aqui.
2. **`SP_FIKON_INTEGRA_MOV_SAIDA`** grava o cabeçalho com os totais do **pedido inteiro** (VLMERCAD, VLENTRADA, VLPRC,
   VLDESCITEM) e chama `SP_FIKON_INTEGRA_MOV_ITSAIDA`.
3. **`SP_FIKON_INTEGRA_MOV_ITSAIDA` — o ponto que causou o problema:** o cursor `CR_INSERE_ITENS` pega **todos** os
   itens do pedido Gemco que estão liberados:
   ```sql
   AND MOV_ITPED.CODFIL = @codfil AND MOV_ITPED.TIPOPED = 0 AND MOV_ITPED.NUMPEDVEN = @numpedven
   AND MOV_ITPED.FLLIBFAT = 'S' AND MOV_ITPED.FILORIG = @filorig
   and MOV_ITPED.TPPED IN ('R', 'P')
   and MOV_ITPED.STATUS = 5
   ```
   e para cada um faz: INSERT na MOV_ITSAIDA, `UPDATE MOV_ITPED SET STATUS = 6, QTFAT = QTFAT + @qtcomp, QTLIB = QTLIB -
   @qtcomp, NUMNOTA = @numnota ...`, baixa o estoque (`SPU_PROLOCI ... -@qtcomp`) e grava o MOV_EXTRATOPROD.
   No fim põe o pedido em 6 (FATURADO) porque não sobrou item em aberto.
   Nada ali compara o item com a NF-e da FIKON: o filtro é só "item liberado no Gemco".

## Correção proposta
**A. Procs (Gemco)** — novo parâmetro opcional com os produtos da nota, sem quebrar quem chama sem ele:
- `SP_FIKON_INTEGRA_MOV_SAIDA` e `SP_FIKON_INTEGRA_MOV_ITSAIDA`: `@coditprods varchar(max) = NULL` — lista de CODITPROD
  separados por vírgula (ex.: `'75960'`). A SAIDA só repassa para a ITSAIDA.
- No cursor da ITSAIDA (a base está em nível de compatibilidade 100, sem `STRING_SPLIT`):
  ```sql
  and (@coditprods is null
       or ',' + replace(@coditprods, ' ', '') + ',' like '%,' + convert(varchar(12), MOV_ITPED.CODITPROD) + ',%')
  ```
- Depois dos itens, além do `VLTOTAL` que já é recalculado, recalcular pelos itens desta nota também `VLMERCAD` e
  `VLDESCITEM` (hoje ficam com o valor do pedido inteiro).
- Com isso o item que não está na nota continua STATUS 5, o pedido fica 8 (FATURADO PARCIAL) e a fila
  `FIKON_INTEGRACAO_PEDIDO` continua consultando a FIKON até a nota que falta sair.

**B. IntegradorFikon** — montar a lista por nota e passar:
- Em `ExtrairFaturamentosIntegracao`, para cada `faturamento` (chave) guardar os produtos que o têm: o `codigo` da FIKON é
  CODITPROD + dígito (ex.: 542982 → 54298), então `CODITPROD = codigo / 10`.
- `ExecutarIntegracaoMovSaida(..., coditprods)` → `@coditprods`.
- A checagem prévia `ConsultarPedidoGemco(...).ItensFaturaveis` passa a contar só os itens da nota.

Limite conhecido: o retorno da FIKON não traz a quantidade **por nota** (só `quantidadeFaturada` do produto). Se um mesmo
item for faturado em duas notas com quantidades diferentes, a proc continua levando a quantidade inteira do item na
primeira. É raro; dá para tratar depois se aparecer.

## Acerto do pedido 14442620
`sql/73_pedido_14442620_item1_volta_status5_PRODUCAO.sql`.
