# Etapa 2 — Integração de caixa na FIKON (base ACAL)

## Onde paramos (registrado em 01/12/2026)
**Pronto e ligado na DFIKON:**
- Classes A, B e E, com a grade da data de corte por loja.
- Monitor sem a parte de despesa.
- Loja 01 com corte em 30/11.
- `urlBase` apontando para o receptor de teste `localhost:9000`, então nada chega ao Gemco.

**Próximos passos:**
1. Rodar de novo o `sql/54` no Gemco DEV (entra a checagem `FLTPEVENTO = 'M'`).
2. Gravar o `2_MonitorCaixaGemco.ijs` novo, com a despesa, na DFIKON (-1890268206).
3. Commitar e publicar a ApiAcal com todos os eventos `CAIXA_*`, incluindo `CAIXA_DESPESA`. Hoje compila, mas não tem commit. Apontar a `urlBase` da DFIKON para uma ApiAcal de teste.
4. O financeiro preenche o de-para `FIKON_CAIXA_DESPESA_EVENTO`. O que ficar sem de-para vai para o evento 89.
5. Teste de ponta a ponta na Loja 01: sangria, fundo de troco e despesa. Conferir na `FIKON_INTEGRACAO_CAIXA` e na `CXA_SANGRIA`.
6. Produção:
   - Gemco: script 54 (os scripts 44, 45 e 46 já rodaram).
   - ACAL: classes A, B e E com a mesma chave, depois os arquivos, depois a Loja 15 na grade, depois a inicialização dos schedulers.

Tudo é aplicado por você no VS Code (`ngin-vfs://ACAL/...`). Os arquivos `.ijs` desta pasta já foram revisados
pelo Douglas; os que substituem um arquivo existente só **acrescentam** linhas (conferido contra o VFS atual).

**Antes de começar:** a ApiAcal com os eventos `CAIXA_SANGRIA`, `CAIXA_FUNDO_TROCO`, `CAIXA_SOBRA` e `CAIXA_FALTA`
precisa estar publicada antes do passo 9. Sem ela, cada registro da fila volta com erro e gasta as 5 tentativas.

Anote as chaves conforme for criando:

| Letra | O que é | Chave |
|---|---|---|
| A | classe "Exportação Gemco Lancamentos Caixa" | -1890268208 |
| B | classe "Eventos de Caixa Gemco" | -1890268207 |
| C | arquivo `MonitorCaixaGemco.ijs` | -1890268206 |
| D | arquivo `Gemco Integracao - Monitor Caixa.ijs` | -1890268205 |
| E | classe "Vinculos entre estabelecimentos e integrações gemco" (vínculos, tabela VINCULA) | -1890268202 |

Criadas na DFIKON (base de desenvolvimento) em 30/11/2026. Os arquivos `3_`, `4_` e `6_` já estão com essas chaves.
**Na ACAL**, as classes A, B e E precisam existir com a mesma chave (Explorador de classes), senão o exportador
não envia a fila (foi o que aconteceu com a transferência).

## 1. Classes
1. Em `/Dados/Troca de dados/Integração/Fikon`, crie a classe **Exportação Gemco Caixa** (pasta vazia, igual a
   "Exportação Gemco Vendas"). Anote a chave em **A**.
2. Na mesma pasta onde estão **Eventos de Integração Gemco** (-1890269105) e **Eventos De Venda** (-1890268411),
   crie a classe **Eventos de Caixa Gemco**. Anote a chave em **B**.
   (Meu acesso de leitura não abre essa pasta; ela é a classe -1890269106.)

## 2. Estabelecimentos do caixa (com data de corte por estabelecimento)
Mesmo padrão da grade "Usuários do App" (Configurações App Fikon): uma classe de vínculos com registros.
1. Em `/Dados/Auxiliares/de Cadastros/Vínculos/Vínculos de Estabelecimentos`, crie a classe
   **Vinculos entre estabelecimentos e integrações gemco**. Anote a chave em **E** (DFIKON: -1890268202).
2. Dentro dela, crie o arquivo `0100 Fikon.ic` com o conteúdo de `10_classe Estabelecimentos do Caixa Gemco - 0100 Fikon.ic`
   (Estabelecimento = `ESTABELECI`; Data de corte = `DATA`, campo herdado de Vínculos de Estabelecimentos; os demais
   campos herdados ficam ocultos, como nas classes-irmãs).
3. Preencha `ConstGemcoIntegracao.Classes.ESTABELECIMENTOS_CAIXA = E` no `4_`.
4. Substitua a tela `/Menu/Administração do sistema/Integração/Configurações/Configurações Gemco Integração.ip`
   por `9_Configuracoes Gemco Integracao.ip` (só acrescenta a grade "Estabelecimentos do caixa", grupo Caixa).
5. Na tela, inclua uma linha por loja: ACAL Loja 15 (278717); DFIKON Loja 01 (38280), com a data de corte.

A data de corte de cada loja não pode ser anterior ao dia em que a tesouraria dela parar de lançar à mão: o que
foi lançado à mão no Gemco entraria de novo (a proteção contra repetição é por operação da FIKON, não contra o
lançamento manual). Ao incluir uma loja nova, ou antecipar a data de uma loja, depois que o monitor já roda, a
próxima execução lê essa loja desde a data de corte (a marca de versão guarda as lojas e datas já acompanhadas).

**Ordem de aplicação (revisada pelo Douglas):** classe E e `.ic` → `4_` Const já com a chave E → `2_` Monitor
logo em seguida (ou com o agendamento parado entre os dois) → `9_` tela → apagar as configurações antigas →
cadastrar as lojas na grade. Na ACAL, leve a classe E com a **mesma chave** (Explorador de classes); os registros
da grade são dados e são cadastrados na ACAL pela tela.

As configurações `inn.integracao.webhookPdv.estabelecimentos` e `inn.integracao.webhookPdv.dataInicial`
criadas na DFIKON em 30/11 deixaram de ser usadas e podem ser apagadas.

## 3. `1_IntegradorGemco.ijs`
Substitua o conteúdo de `/products/Fikon/library/integração/scripts/IntegradorGemco.ijs`.
Acrescenta a classe de caixa ao exportador. Precisa estar gravado antes de existir qualquer registro da classe nova.

## 4. `2_MonitorCaixaGemco.ijs`
Crie `/products/Fikon/library/integração/monitores/MonitorCaixaGemco.ijs` com este conteúdo. Anote a chave em **C**.

## 5. `3_Gemco Integracao - Monitor Caixa.ijs`
Crie `/products/Fikon/library/integração/scripts/Gemco Integracao - Monitor Caixa.ijs`, trocando
`__includeOnce(0)` por `__includeOnce(C)`. Anote a chave em **D**.

## 6. `4_ConstGemcoIntegracao.ijs`
Substitua o conteúdo de `/products/Fikon/library/integração/ConstGemcoIntegracao.ijs`, preenchendo:
- `ConstGemcoIntegracao.Eventos.CAIXA = B`
- `ConstGemcoIntegracao.Integracao.EXPORTACAO_EVENTOS_CAIXA = A`
- `ConstGemcoIntegracao.Scripts.MONITOR_DE_CAIXA = D`

## 7. `5_GerenciadorSchedulersGemco.ijs`
Substitua o conteúdo de `/products/Fikon/library/integração/GerenciadorSchedulersGemco.ijs`.
O Monitor de Caixa entra direto na lista (versão gravada na DFIKON em 30/11/2026). Depende do
`ConstGemcoIntegracao` com `MONITOR_DE_CAIXA` preenchido: leve os dois juntos para a ACAL.

## 8. Testes no Scratchpad (só leitura, não gravam nada)
- `7_scratchpad-conferencia-caixa-lojas.js`: com `ESTABELECIMENTOS = []` usa a grade do passo 2. Mostra as
  operações de caixa da loja nos últimos 10 dias e o payload de cada uma. Conferir `versaoIlogMovDispo` não nulo.
- `6_scratchpad-teste-monitor-sem-gravar.js` (trocar o `0` pela chave **C**): roda a consulta do monitor sem gravar.
  Antes da data de corte, a fila vem vazia; depois da primeira sangria da loja, aparece o registro.
- `8_scratchpad-divergencia-conferencia-cega.js`: só quando alguma loja usar a conferência cega (sobra/falta).

## 9. Ligar
Com a ApiAcal publicada, rode
`/products/Fikon/library/integração/scripts/Gemco Integracao - Inicialização dos schedulers.ijs`.
O monitor de caixa passa a rodar no mesmo intervalo dos outros monitores do Gemco.

## Despesa de caixa (CAIXA_DESPESA) — incluída em 30/11/2026
- FIKON: o `MonitorCaixaGemco` também envia o pagamento de pedido de **Provisão de Despesa** (-1899999754 e filhas)
  feito em dinheiro por *Baixa de Títulos*, no PDV ou na retaguarda, **só quando o dinheiro sai de um caixa**
  (disponível da classe Caixas -2007877800). Baixa de vários pedidos de uma vez, pedido com mais de um tipo de despesa
  ou baixa com mais de uma linha de caixa viram "Falha no processamento" com a mensagem do que fazer.
- Gemco: script `sql/54_integracao_caixa_FIKON_despesa.sql` — grava na `CXA_SANGRIA` com o evento do de-para
  `FIKON_CAIXA_DESPESA_EVENTO` (código do recurso FIKON → CODEVE) ou o padrão `FIKON_CAIXA_PARAMETRO.CODEVE_DESPESA` (89).
- ApiAcal: evento `CAIXA_DESPESA` (campos `codigoDespesa`, `nomeDespesa`), publicar junto com os outros eventos de caixa.

## Depois de ligar
- Primeira sangria da Loja 15: conferir no Gemco
  `SELECT * FROM dbgemco.dbo.FIKON_INTEGRACAO_CAIXA ORDER BY ID DESC` e a `CXA_SANGRIA` do caixa 4 ou 3.
- Erros da ApiAcal ficam em `FIKON_LOG_INTEGRADOR` (módulo `CAIXA`); na FIKON, na fila INTEGRACAO da classe A.
- Outra loja: script 46 no Gemco com os caixas dela + uma linha na grade "Estabelecimentos do caixa" com a data de corte dela. Nada mais.
