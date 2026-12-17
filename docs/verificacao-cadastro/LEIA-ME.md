# Verificação diária de cadastro (ACAL)

A rotina roda todo dia às 06:00 e verifica quatro coisas:

- produto sem procedência;
- código de produto repetido;
- mesmo GTIN em produtos diferentes;
- mesmo GTIN repetido no mesmo produto.

Quando acha pendência, manda e-mail. A rotina só lê, não altera nenhum cadastro. Foi revisada pelo Douglas em 10/12/2026.

## Passo a passo (base ACAL; antes, se quiser, na DFIKON)

1. **Testar no Scratchpad.** Cole o conteúdo de `Gemco Integracao - Verificacao de cadastro.ijs` no Scratchpad da base e rode. O resultado é o relatório.
2. **Criar o arquivo no VFS**, na pasta `/products/Fikon/library/integração/scripts/`. É a mesma pasta da "Gemco Integracao - Inicialização dos schedulers.ijs".
   - Nome: `Gemco Integracao - Verificacao de cadastro.ijs`.
   - Conteúdo: o deste arquivo.
   - Anote a chave que o arquivo receber.
3. **Incluir a constante** em `ConstGemcoIntegracao.ijs` (-1890269120), logo depois de `MONITOR_DE_CAIXA`:

   ```javascript
   ConstGemcoIntegracao.Scripts.VERIFICACAO_CADASTRO = <chave do arquivo>; /* Gemco Integracao - Verificacao de cadastro.ijs */
   ```

4. **Incluir o agendamento** em `GerenciadorSchedulersGemco.ijs` (-1890269117), no array de `getScriptsParaAgendamentoAutomatico`, depois do Monitor de Caixa:

   ```javascript
   {
       nome: 'Gemco Integracao - Verificação de cadastro',
       script: ConstGemcoIntegracao.Scripts.VERIFICACAO_CADASTRO,
       intervalo: '06:00',
       periodoExecucao: 'diario'
   }
   ```

5. **Criar a configuração de destinatários**, do tipo texto: `inn.integracao.webhookPdv.emailsVerificacaoCadastro`.
   - Deve ficar junto das outras do mesmo prefixo, como a `inn.integracao.webhookPdv.urlBase`.
   - Valor: e-mails separados por `;` ou `,`.
   - Sem essa configuração, a rotina só grava no log.
6. **Rodar o script** "Gemco Integracao - Inicialização dos schedulers" (-1890269115), **só no Engine servidor**. Em mais de um Engine, saem e-mails em dobro.
7. **Conferir no Agendador de Scripts:** a tarefa deve aparecer como diária, às 06:00 e habilitada. Se rodar a inicialização de novo, ela atualiza a tarefa, sem duplicar.

## Observações

- A tarefa só existe enquanto `inn.integracao.webhookPdv.habilitada` estiver ligada. Se desligarem a integração, a verificação é removida junto.
- Se a rotina falhar, o erro e a pilha vão para o log, e ela não é relançada. Isso evita a reexecução a cada minuto que o agendador faz com tarefa que falha.
- O log do Engine recebe só o resumo. O relatório completo vai no e-mail e no resultado do Scratchpad.
