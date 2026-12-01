/*
 * SCRATCHPAD - SOMENTE LEITURA. Use depois de criar MonitorCaixaGemco.ijs, as classes e
 * preencher ConstGemcoIntegracao e as configurações.
 * Chama só monitor.consulta(): monta INTEGRACAO e EVENTO em memória e NÃO chama grava().
 */
/* globals MonitorCaixaGemco */
__includeOnce(-1890268206); /* MonitorCaixaGemco.ijs */

var monitor = new MonitorCaixaGemco();
var dados = monitor.consulta(); /* não grava; grava(dados) é que faria o applyUpdates */

var fila = [];
if (dados.exportacao) {
    for (dados.exportacao.first(); !dados.exportacao.eof; dados.exportacao.next()) {
        fila.push({
            crpedido: dados.exportacao.num('CRPEDIDO'),
            status: dados.exportacao.num('STATUS'),
            mensagemerro: dados.exportacao.str('MENSAGEMERRO'),
            dadospedido: dados.exportacao.str('DADOSPEDIDO')
        });
    }
}

JSON.stringify({
    ultimoEvento: dados.ultimoEvento.isEmpty ? null : dados.ultimoEvento.str('OBSERVACAO'),
    observacaoQueSeriaGravada: monitor.internoObtemObservacaoEvento(dados),
    totalNaFila: fila.length,
    fila: fila,
    log: monitor.log
}, null, 2);
