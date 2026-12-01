# Projeto: integração das operações de caixa FIKON → Gemco

26/11/2026 · Base FIKON: ACAL · Gemco: dbgemco (produção) · Loja piloto: filial 15 (DM)

## 1. Objetivo

As operações que o operador faz no caixa da FIKON (sangria, fundo de troco, suprimento, sobra, falta, despesa
paga no caixa, abertura e fechamento) devem entrar no Gemco automaticamente, como se tivessem sido feitas no PDV
do Gemco, para a tesouraria fechar o caixa e conciliar o depósito sem digitação manual.

Hoje as sangrias do caixa FIKON da filial 15 (caixa 4 / operador 24 PDVFIKON) são lançadas à mão no Gemco
(retaguarda GEMCOCAIXA): 4 sangrias de 19 a 25/11, R$ 451,58. Fundo de troco, sobra e falta da FIKON não chegam.

## 2. Como o Gemco grava hoje (filial 15, últimos 10 dias, produção)

| Operação | Tabela | Como fica |
|---|---|---|
| **Sangria** | `CXA_SANGRIA` | `CODEVE 38` (SANGRIA), `FORMA 1` (dinheiro), `VALOR` positivo, `DATA`, `NUMCXA`, `NUMMOV`, `CODOPER`, `CODOPGER` (supervisor), `NUMPRC` = nº da sangria no movimento (1, 2, 3...), `NUMLAN` = linha dentro da sangria (1 = dinheiro, 2 = sobra), `SEQSANGRIA` (sequência por filial na tabela `SEQSANGRIA`), `OBSLAN`, `STATUS 2`, `IDENTPROC`. Chave lógica (trigger): `CODFIL, DATA, NUMPRC, NUMLAN, NUMCXA`. 32 sangrias na filial 15 (R$ 22.286,67). |
| **Sobra de caixa** | `CXA_LANCTO` + `CXA_SANGRIA` | `CXA_LANCTO`: `CODEVE 36` (SOBRA DE CAIXA), `FORMA 67`, `TIPOPED 6`, `NUMPED` sequencial, `STATUS 2`. E a mesma sobra sai numa linha de sangria com `FORMA 67` (`NUMLAN 2`). Ex.: 16/11 R$ 0,20 e 18/11 R$ 0,02, caixa 3 / operador 13. |
| **Quebra (falta)** | `CXA_SANGRIA` | `CODEVE 37` QUEBRA DE CAIXA, `FORMA 1`, `VALOR` positivo, `STATUS 2`, `NUMPRC = NUMLAN` = próximo do caixa no dia, `SEQSANGRIA` nulo, `OBSLAN` "QUEBRA DE CAIXA REALIZADA PELO USUARIO 599" (conferência do GemcoCaixa). Ex.: filial 15, caixa 4, 10/12/2025, R$ 0,01. |
| **Sobra lançada na conferência (retaguarda)** | `CXA_LANCTO` | `CODEVE 36`, `FORMA 1` (dinheiro), `NUMPED 0`, `TIPOPED 6`, `SERIE 'X'`, `NUMNOT 0`, `TPNOTA 0`, `STATUS 2`, `NUMPRC = NUMLAN` = próximo do caixa no dia, `OBSLAN` "SOBRA DE CAIXA REALIZADA PELO USUARIO599". Ex.: filial 17, 19/11/2026. (A sobra do PDV usa `FORMA 67` e `NUMPED` da `SEQRECRECEB` da filial.) |
| **Fundo de troco** | `CXA_MOVIMENTO.SALDOINI` | Ex.: caixa 4 / operador 14 em 21/11 com `SALDOINI 150`. Não há evento de suprimento no cadastro (`CXA_EVENTO`). |
| **Despesa paga no caixa** | `CXA_SANGRIA` | Evento da despesa (ex.: `CODEVE 133` VALE REFEICAO LOJAS FISICAS, R$ 102,17 em 21/11). |
| **Abertura / fechamento** | `CXA_MOVIMENTO` | `SITUACAO 'I'` aberto / `'F'` fechado, `NUMMOV`, `DATAINI`, `DATAFIM`. Para o caixa FIKON o movimento já é aberto pelo job `Rotinas - 17_INSERE_CXA_MOVIMENTO` (script 35). |
| **Recebimento de título** | `CXA_LANCTO` | `CODEVE 39` RECTITULOS, `TIPOPED 6` (fora do escopo desta fase). |

Trigger `CXA_SANGRIA_TR_INS`: replica/integra (FLINT/FLREPLICA) e leva a sangria em dinheiro para a
movimentação de conta corrente (`MOV_CONTACOR`) — por isso a sangria precisa entrar pelo mesmo caminho do PDV.

## 3. Como a FIKON grava (Frente de Loja / Store, VFS da ACAL)

| Operação | Onde | Identificação |
|---|---|---|
| Sangria / suprimento em dinheiro | `MOVDISPO` (2 linhas: caixa e contrapartida) + `EVENTO`, ligados por `CHCRIACAO` | `EVENTO.CLASSE`: Sangria `-1896047573`, Sangria fim de período `-1896045259`, Suprimento `-1896047572`, Suprimento início de período (fundo de troco) `-1896045258`. Sinal do `MOVDISPO.VALOR` na linha do caixa. |
| Sobra / falta | Conferência cega no fim do período: par `MOVDISPO` "Divergência de Conferência Cega (chave)" + `EVENTO -1896045485` | Sobra = valor positivo na linha do caixa; falta = negativo. Digitado e sistema nos eventos da conferência. Só dinheiro. |
| Abertura / fechamento | `EVENTO -1896048345` / `-1896048346` | caixa, estabelecimento, data, hora |
| Entrada do operador | `EVENTO -1896048348` | terminal, chave da conferência cega (turno) |
| Despesa no caixa | `PEDIDO` de despesa + baixa com `MOVDISPO` + `EVENTO -1896047571` | recurso/classe da despesa no pedido |
| Estorno | o PDV não estorna; só exclusão/edição pelo Financeiro (aparece na ILOG) | |

- Caixa = "disponível" do terminal (`MOVDISPO.CAIXA`/`DISPONIVEL`); operador = `MOVDISPO.PESSOA`/`EVENTO.USUARIO`;
  supervisor = `EVENTO.AGENTE`; turno = `CHCONFERENCIACEGA`.
- `MOVDISPO` e `EVENTO` não têm cache e têm `VERSAO` → monitor incremental pela ILOG (como os monitores de venda).

## 3.1 Validação com dados da Loja 15 (16 a 26/11/2026)

**FIKON** (script de Scratchpad, MOVDISPO + EVENTO):

| Data | Caixa FIKON | Operação | Valor | Operador |
|---|---|---|---|---|
| 19/11 16:24 | CX 01 DM | Sangria → Cx Tesouraria DM | 100,00 | Jersia Mayara |
| 19/11 16:25 | CX 01 DM | Sangria → Cx Tesouraria DM | 150,00 | Jersia Mayara |
| 19/11 16:28 | CX 01 DM | Sangria de fechamento | 85,64 | Jersia Mayara |
| 24/11 18:02 | CX 01 DM | Sangria de fechamento | 90,94 | Suellen Priscilla |
| 26/11 08:13 | CX 01 DM | Fundo de troco | 150,00 | Jersia Mayara |

- Dois caixas: **CX 01 DM** (todos os dias) e **CX 02 DM** (só 18/11). Contrapartida das sangrias: **Cx Tesouraria DM**.
- Abertura e fechamento de período todos os dias; entrada de operador várias vezes ao dia (operadores reais,
  não um operador único).
- **Nenhum evento de conferência cega** → a Loja 15 não usa a conferência cega; a FIKON não calcula sobra/falta.
- Nenhuma despesa paga no caixa, nenhuma sangria em cheque, nenhuma sangria sem movimentação.

**Gemco** (caixa da FIKON, operador 24 PDVFIKON):

| Data | Caixa | Vendas em dinheiro integradas | Sangria lançada à mão | Fundo de troco |
|---|---|---|---|---|
| 19/11 | 4 | 95,65 | 95,65 | — |
| 24/11 | 4 | 112,93 | 112,93 | 0 |
| 25/11 | 4 | 243,00 | 243,00 | 0 |
| 26/11 | 4 | 156,00 | — | 0 |

**Conclusões:**
1. Hoje a tesouraria **zera** o caixa da FIKON no Gemco lançando uma sangria igual às vendas em dinheiro do dia;
   não são as sangrias reais da FIKON (19/11: FIKON 335,64 × Gemco 95,65; 24/11: 90,94 × 112,93; 25/11: nenhuma
   sangria na FIKON × 243,00 no Gemco — a venda de R$ 243,00 foi devolvida, devolução 11).
2. Com a integração, o caixa da FIKON no Gemco passa a ter o movimento real (fundo + vendas − sangrias ±
   devoluções). A tesouraria precisa **parar o lançamento manual** no dia em que a integração entrar.
3. Para fechar no Gemco, além de sangria e fundo de troco, entram as devoluções/trocas em dinheiro feitas no caixa
   (a conferir como a FIKON paga a devolução em dinheiro e como o Gemco registra: evento 29 DEV AVISTA).
4. Sobra/falta não vêm da FIKON enquanto a loja não usar a conferência cega (fase 3 depende dessa decisão).
5. De-para dos caixas a confirmar: **CX 01 DM → caixa 4** (série U05) e **CX 02 DM → caixa 3** (série U06),
   operador 24 PDVFIKON; o nome do operador real da FIKON vai no `OBSLAN`.
6. Volume pequeno (5 operações em 10 dias): a fase 2 pode começar só com sangria e fundo de troco.

## 4. Desenho da solução

```
FIKON (ACAL)                                   ApiAcal                       Gemco
MonitorCaixaGemco (novo)  ──► INTEGRACAO  ──►  webhook /fikon (eventos   ──► procs SP_FIKON_CAIXA_*
  MOVDISPO + EVENTO por VERSAO   "Exportação     CAIXA_*)                     CXA_SANGRIA / CXA_LANCTO /
                                 Gemco Caixa"                                  CXA_MOVIMENTO
                       ExportadorGemcoIntegracao (já existe)                  FIKON_INTEGRACAO_CAIXA (controle)
```

### 4.1 FIKON
- `MonitorCaixaGemco` herdando de `MonitorExportacao` (modelo: `MonitorFechamento` do Portal de convênios):
  - consulta A: `MOVDISPO` com `OPERACAOORIGEM = Transferência`, linha do caixa, + `EVENTO` de sangria/suprimento;
  - consulta B: `EVENTO` de abertura, fechamento, conferência cega (sobra/falta) e despesa;
  - remoções pela ILOG → evento `CAIXA_ESTORNO`.
- Classes novas: "Exportação Gemco Caixa" (fila `INTEGRACAO`) e evento em "Eventos de Integração Gemco";
  constantes em `ConstGemcoIntegracao.ijs`; scheduler igual ao de transferência.
- Envio pelo `ExportadorGemcoIntegracao` atual (sem mudança).

Payload (array, mesmo envelope dos outros eventos):
```json
[{ "evento": "CAIXA_SANGRIA", "chCriacao": 123, "estabelecimento": 278717, "caixaFikon": 456,
   "operador": "...", "autorizador": "...", "valor": 243.00, "formaPagamento": "DH",
   "dataEmissao": "2026-11-25T15:10:00", "historico": "Sangria", "fechamento": false,
   "chConferenciaCega": 789 }]
```
Eventos: `CAIXA_SANGRIA`, `CAIXA_FUNDO_TROCO`, `CAIXA_SUPRIMENTO`, `CAIXA_SOBRA`, `CAIXA_FALTA`, `CAIXA_DESPESA`,
`CAIXA_ABERTURA`, `CAIXA_FECHAMENTO`, `CAIXA_ESTORNO`.

### 4.2 ApiAcal
- Rota do webhook já existente recebe os eventos `CAIXA_*` e chama a proc de cada um.
- Erro → HTTP 400 (a FIKON reenvia até 5 vezes); erros gravados na `FIKON_LOG_INTEGRADOR` (módulo `CAIXA`).

### 4.3 Gemco
- **De-para do caixa**: a FIKON identifica o caixa pelo disponível; o Gemco por `CODFIL/NUMCXA/CODOPER`.
  Decidido: aproveitar a `FIKON_CAD_CAIXA` (CODFIL, SERIE → CAIXA, CODOPER), que o cupom já usa, com as colunas
  novas `CODIGO_FIKON` / `CAIXA_FIKON` dizendo qual caixa da FIKON emite cada série. Estabelecimento → filial pela
  `FIKON_VINCULO_FILIAL`.
- **Controle / idempotência**: tabela `FIKON_INTEGRACAO_CAIXA (CHCRIACAO_FIKON, EVENTO, CODFIL, NUMCXA, DATA,
  NUMPRC, NUMLAN, TABELA, STATUS, DTINCLUSAO)` com chave única em `CHCRIACAO_FIKON + EVENTO`. Reenvio do mesmo
  evento não duplica; o estorno acha o lançamento pela chave da FIKON.
- Procs:
  - `SP_FIKON_CAIXA_SANGRIA`: `CXA_SANGRIA` com `CODEVE 38`, `FORMA 1` (cheque: forma a definir), `NUMMOV` do
    movimento aberto do dia (`CXA_MOVIMENTO`), `NUMPRC` = próximo do caixa/data, `NUMLAN 1`, `SEQSANGRIA` da
    `SEQSANGRIA` (com lock), `CODOPGER` pelo supervisor (de-para opcional), `OBSLAN` = histórico da FIKON,
    `IDENTPROC 'INTEGRADOR FIKON'`, `STATUS 2`.
  - `SP_FIKON_CAIXA_SOBRA_FALTA` (script 45): grava como a conferência do GemcoCaixa. Sobra = `CXA_LANCTO
    CODEVE 36 / FORMA 1 / NUMPED 0 / SERIE 'X'`; falta = `CXA_SANGRIA CODEVE 37 / FORMA 1`. Usa dinheiro e não a
    forma 67 do PDV porque a sangria da FIKON já leva todo o dinheiro da gaveta (sobra incluída) na forma 1. Assim o
    caixa fecha: vendas em dinheiro + fundo + sobra − falta = sangrias.
  - `SP_FIKON_CAIXA_MOVIMENTO`: fundo de troco → `CXA_MOVIMENTO.SALDOINI` do movimento do dia; abertura/fechamento
    → `SITUACAO`, `DATAFIM`, `HORAFIM` (fase 2; hoje o job 17 abre o movimento).
  - `SP_FIKON_CAIXA_DESPESA`: `CXA_SANGRIA` com o `CODEVE` da despesa (de-para recurso/classe FIKON → evento).
  - `SP_FIKON_CAIXA_ESTORNO`: remove/cancela o lançamento gravado (pela `FIKON_INTEGRACAO_CAIXA`).

## 4.4 Fase 2 — o que já está pronto (26/11/2026)

**Regra: nada fixo por loja.** A Loja 15 é o piloto, mas tudo vale para as outras lojas da ACAL. Filial, caixa,
operador, eventos, forma, status e série vêm de tabela; uma loja nova entra só com dados (script 46) e com o
estabelecimento dela na configuração do monitor.

**Gemco — `sql/44_integracao_caixa_FIKON_sangria_fundo_troco.sql`** (estrutura e procs; testado no DEV com rollback):
- `FIKON_CAIXA_PARAMETRO`: eventos de sangria, sobra e quebra, forma dinheiro, STATUS, TIPOPED e série da sobra.
  `CODFIL 0` = padrão de todas as filiais, preenchido a partir da `CXA_EVENTO` (RESEVE + FLTPEVENTO). Uma linha com o
  CODFIL da loja sobrepõe o padrão só para ela.
- `FIKON_CAD_CAIXA` (a mesma do cupom, do pedido e do job 17): ganha `CODIGO_FIKON` e `CAIXA_FIKON` (opcionais).
  Quem já usa a tabela lista as colunas pelo nome, então nada muda para eles. Um caixa FIKON pode ter mais de uma
  série, desde que todas apontem para o mesmo caixa/operador do Gemco.
- `FIKON_INTEGRACAO_CAIXA`: controle por `CHCRIACAO + EVENTO` (não duplica).
- `SP_FIKON_CAIXA_CONTEXTO`: resolve filial (`FIKON_VINCULO_FILIAL`), caixa/operador (`FIKON_CAD_CAIXA`, a chave do
  disponível antes do código) e parâmetros; erros 50102–50105 (50105 = caixa FIKON ligado a mais de um caixa).
- `SP_FIKON_CAIXA_MOVIMENTO_DIA`: acha ou abre o movimento do caixa no dia (próximo NUMMOV do caixa).
- `SP_FIKON_CAIXA_SANGRIA`: `CXA_SANGRIA` com o evento de sangria e a forma dinheiro dos parâmetros, `NUMPRC`
  seguinte do caixa no dia, `NUMLAN 1`, `SEQSANGRIA` da filial, `OBSLAN` "SANGRIA [FECHAMENTO] FIKON <operador>",
  `IDENTPROC` com a chave e a hora da FIKON.
- `SP_FIKON_CAIXA_FUNDO_TROCO`: soma no `SALDOINI` do movimento do dia (abre com o fundo se não existir).

**Gemco — `sql/45_integracao_caixa_FIKON_sobra_falta.sql`** (testado no DEV com rollback):
- `SP_FIKON_CAIXA_SOBRA_FALTA(@tipo 'SOBRA'|'FALTA')`: sobra na `CXA_LANCTO`, falta (quebra) na `CXA_SANGRIA`,
  com eventos/forma/status/série dos parâmetros; idempotente (eventos `CAIXA_SOBRA` / `CAIXA_FALTA`).

**Gemco — `sql/46_carga_de_para_caixa_FIKON.sql`** (dados): preenche `CODIGO_FIKON` nas linhas da `FIKON_CAD_CAIXA`
por filial + série. Não cria linha: a série já precisa estar cadastrada com caixa e operador (a mesma usada pelo
cupom). Valida vínculo da filial, série cadastrada e caixa FIKON ambíguo antes de gravar. Hoje traz a Loja 15:
`U05 → CX 01 DM`, `U06 → CX 02 DM` (**confirmar**). Bloco opcional para parâmetro próprio de uma loja.

Teste no DEV com duas lojas na mesma transação (filiais 15 e 9, rollback no fim):
- fundo de troco 150 no `SALDOINI`, sangria NUMPRC 1, sobra NUMPRC 2;
- a filial 9 usou o próprio parâmetro (série da sobra 'Z') e a 15 usou o padrão;
- reenvio = `JA_INTEGRADO`; caixa sem de-para = erro 50103; estabelecimento sem vínculo = erro 50102.

**ApiAcal** (compila; sem commit): eventos `CAIXA_SANGRIA`, `CAIXA_FUNDO_TROCO`, `CAIXA_SOBRA` e `CAIXA_FALTA` →
`integrarOperacaoCaixaGemco` (valida, chama a proc, `JA_INTEGRADO` vira sucesso, erro em `FIKON_LOG_INTEGRADOR`
módulo `CAIXA`). Nada de loja fixo: o estabelecimento vem no payload.

**FIKON**: monitor de caixa revisado pelo Douglas (`MonitorCaixaGemco_revisado.ijs`). Lojas pela configuração
`inn.integracao.webhookPdv.estabelecimentosCaixa`; data de corte obrigatória em `.dataLimiteConsultaInicialCaixa`.
Sobra/falta pela divergência da conferência cega. Scratchpads de conferência recebem as lojas no topo (ou pela
mesma configuração).

**Implantar uma loja** (a Loja 15 é a primeira):
1. Scripts 44 e 45 no Gemco (uma vez só).
2. Script 46 com os caixas da loja (confirmar caixa e operador).
3. ApiAcal publicada (uma vez só).
4. Classes, configurações e monitor na FIKON (uma vez só, na ordem do Douglas).
5. Estabelecimento da loja em `estabelecimentosCaixa`.
6. **No mesmo dia**, a tesouraria para de lançar à mão as sangrias daquele caixa no Gemco.

## 5. Fases

1. **Validação (sem código)**: script de Scratchpad na ACAL listando as operações de caixa da Loja 15 dos últimos
   dias (MOVDISPO/EVENTO) e comparação com o que foi lançado à mão no Gemco; respostas da seção 6.
2. **Sangria e despesa** (maior volume e já lançadas à mão): de-para do caixa, tabela de controle, proc de sangria,
   evento na ApiAcal, monitor na FIKON (só sangria). Piloto na filial 15.
3. **Fundo de troco, sobra e falta.**
4. **Abertura, fechamento e estorno.**
5. Demais lojas FIKON.

## 6. Pontos a decidir com a tesouraria / TI

1. Suprimento avulso (fora do fundo de troco): o Gemco não tem evento de suprimento. Somar no `SALDOINI` ou criar
   evento novo?
2. ~~Quebra de caixa~~ — decidido: evento 37 na `CXA_SANGRIA`, forma 1, como a conferência do GemcoCaixa (script 45).
3. A Loja 15 ainda não usa a conferência cega na FIKON. Sobra/falta já ficam integradas e entram quando ela passar a usar.
4. Sangria em cheque é usada? (na FIKON segue outro caminho, pela carteira de títulos).
5. De-para das despesas da FIKON (recurso/classe) para os eventos de despesa do Gemco (133, 89, 87...).
6. O supervisor da FIKON (`AGENTE`) precisa virar `CODOPGER` no Gemco?
7. Depois da integração, a tesouraria para de lançar à mão as sangrias do caixa 4/24 (evitar duplicidade).
