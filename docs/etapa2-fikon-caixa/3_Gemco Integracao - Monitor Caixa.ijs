/* globals MonitorCaixaGemco */
__includeOnce(-1890268206); /* MonitorCaixaGemco.ijs */
const monitor = new MonitorCaixaGemco();
monitor.log.push("=== INICIANDO MONITOR DE CAIXA (SANGRIA, FUNDO DE TROCO, SOBRA E FALTA) ===");

let dados = monitor.consulta();

if (dados && !dados.exportacao.isEmpty) {
    monitor.log.push("Finalizado! Versão salva no banco: " + monitor.grava(dados));
} else {
    monitor.log.push('Nenhuma operação de caixa nova elegível para integração.');
}

monitor.log.join('\n');
