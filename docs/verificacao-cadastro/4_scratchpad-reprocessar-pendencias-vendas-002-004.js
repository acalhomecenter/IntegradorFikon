/* global ExportadorGemcoIntegracao, getStackTrace, XMLHttpRequest */
var database = require('@nginstack/engine/context/database');
var dbCache = require('@nginstack/engine/context/dbCache');
var queryUtilities = require('@nginstack/engine/lib/database/QueryUtilities').getInstance();
__includeOnce(-1890269110); /* ExportadorGemcoIntegracao.ijs */

/*
 * ACAL - reprocessa (reenvia para a ApiAcal / Gemco) duas pendências da integração FIKON -> Gemco que ficaram
 * "Pendente" desde 18/11/2026 e que o processador automático não pega mais: o DistribuidorPendencias só
 * considera registros com DATAINCLUSAO nos últimos 15 dias.
 *   2053058 - VENDA 002 (U05): o cupom já está gravado e ativo no Gemco; a ApiAcal deve responder
 *             "Cupom já estava gravado no Gemco." (sucesso) e a pendência vira Processado.
 *   2053655 - VENDA 004 (série 6): nota cancelada na FIKON; a ApiAcal atual grava o cupom no Gemco e já cancela.
 * Faz o mesmo que o ProcessadorPendencias faz com cada registro: chama ExportadorGemcoIntegracao.executa, que
 * envia o DADOSPEDIDO para a URL configurada e, com HTTP 2xx, grava STATUS = Processado. Se der erro, grava
 * STATUS = Falha no processamento, soma 1 em TENTATIVA e guarda o erro em OBSERVACAO (igual ao processador).
 * Aceita registros Pendentes ou em Falha no processamento, para poder rodar de novo se a primeira tentativa falhar.
 * A simulação confere se o Scratchpad tem o que precisa para enviar (XMLHttpRequest, preparaLote/finalizaLote, URL).
 * Rode com APLICAR = false (só mostra o que seria enviado) e depois com true. Com true ENVIA para o Gemco.
 * Revisado pelo Douglas em 15/12/2026.
 */
var APLICAR = false;

var CLASSE_VENDA = -1890268408;            /* pendências de VENDA da integração FIKON -> Gemco */
var STATUS_PENDENTE = -1896982979;         /* Pendente */
var STATUS_EM_PROCESSAMENTO = -1896953313; /* Em Processamento */
var STATUS_FALHA = -1896953311;            /* Falha no processamento */
var CHAVES = [2053058, 2053655];

var relatorio = { aplicar: APLICAR, encontrados: 0, verificacoes: {}, resultados: [], pulados: [] };

function extrairRespostaHttp(log, inicio) {
    var linhas = [];
    for (var indice = inicio; indice < log.length; indice++) {
        if (log[indice].indexOf('Status HTTP') === 0 || log[indice].indexOf('Resposta HTTP') === 0) {
            linhas.push(log[indice]);
        }
    }
    return linhas.join(' | ');
}

var integracao = database.query('select * from INTEGRACAO ' + queryUtilities.clauseWhereOfKeys('where', 'CHAVE', CHAVES));
var validos = {};
for (integracao.first(); !integracao.eof; integracao.next()) {
    relatorio.encontrados++;
    var chave = integracao.num('CHAVE');
    var statusAtual = integracao.num('STATUS');
    if (integracao.num('CLASSE') !== CLASSE_VENDA) {
        relatorio.pulados.push(chave + ': classe diferente da esperada');
        continue;
    }
    if (statusAtual !== STATUS_PENDENTE && statusAtual !== STATUS_FALHA) {
        relatorio.pulados.push(chave + ': status ' + statusAtual + ' (só reprocessa Pendente ou Falha no processamento)');
        continue;
    }
    if (integracao.str('DADOSPEDIDO').indexOf('"evento":"VENDA"') < 0) {
        relatorio.pulados.push(chave + ': DADOSPEDIDO não é de VENDA');
        continue;
    }
    validos[chave] = true;
}
if (relatorio.encontrados !== CHAVES.length) {
    relatorio.pulados.push('Esperava ' + CHAVES.length + ' registros, achou ' + relatorio.encontrados);
}

var exportador = new ExportadorGemcoIntegracao();
var faltando = [];
if (typeof XMLHttpRequest === 'undefined') {
    faltando.push('XMLHttpRequest no Scratchpad');
}
if (typeof exportador.preparaLote !== 'function' || typeof exportador.finalizaLote !== 'function') {
    faltando.push('preparaLote/finalizaLote no ExportadorGemcoIntegracao da base');
}
if (!exportador.urlWebhook) {
    faltando.push('URL do webhook (urlBase) nas configurações');
}
relatorio.verificacoes = { urlWebhook: exportador.urlWebhook, faltando: faltando };
if (APLICAR && faltando.length > 0) {
    throw new Error('Nada foi enviado nem gravado. Falta: ' + faltando.join('; '));
}

if (APLICAR) {
    exportador.preparaLote(integracao);
}
try {
    for (integracao.first(); !integracao.eof; integracao.next()) {
        var chaveAtual = integracao.num('CHAVE');
        if (!validos[chaveAtual]) {
            continue;
        }
        var resumo = chaveAtual + ' (pedido ' + integracao.num('CRPEDIDO') + ', status ' + integracao.num('STATUS') +
            ', ' + integracao.num('TENTATIVA') + ' tentativas)';
        if (!APLICAR) {
            relatorio.resultados.push(resumo + ': seria reenviado para ' + exportador.urlWebhook);
            continue;
        }
        var inicioLog = exportador.log.length;
        try {
            integracao.edit();
            integracao.setField('STATUS', STATUS_EM_PROCESSAMENTO);
            integracao.setField('DATAULTIMOPROCESSAMENTO', dbCache.dbDate);
            integracao.setField('HORAULTIMOPROCESSAMENTO', dbCache.dbDate.toString('hh:nn:ss'));
            integracao.post();
            integracao.applyUpdates(false, false);
            exportador.executa(integracao); /* com HTTP 2xx grava STATUS = Processado */
            relatorio.resultados.push(resumo + ': PROCESSADO - ' + extrairRespostaHttp(exportador.log, inicioLog));
        } catch (erro) {
            integracao.edit();
            integracao.setField('STATUS', STATUS_FALHA);
            integracao.setField('DATAULTIMOPROCESSAMENTO', dbCache.dbDate);
            integracao.setField('HORAULTIMOPROCESSAMENTO', dbCache.dbDate.toString('hh:nn:ss'));
            integracao.setField('TENTATIVA', integracao.num('TENTATIVA') + 1);
            integracao.setField('OBSERVACAO', erro.message + '\n\nStack Trace: ' + getStackTrace());
            integracao.post();
            integracao.applyUpdates(false, false);
            relatorio.resultados.push(resumo + ': FALHA - ' + erro.message);
        }
    }
} finally {
    if (APLICAR) {
        exportador.finalizaLote();
    }
}
if (!APLICAR) {
    relatorio.observacao = 'SIMULAÇÃO: nada foi enviado nem gravado';
}

JSON.stringify(relatorio, null, 2);
