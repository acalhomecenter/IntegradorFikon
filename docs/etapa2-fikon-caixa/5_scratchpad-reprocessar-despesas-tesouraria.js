/* global ExportadorGemcoIntegracao, getStackTrace, XMLHttpRequest */
var database = require('@nginstack/engine/context/database');
var dbCache = require('@nginstack/engine/context/dbCache');
var queryUtilities = require('@nginstack/engine/lib/database/QueryUtilities').getInstance();
__includeOnce(-1890269110); /* ExportadorGemcoIntegracao.ijs */

/*
 * ACAL - reprocessa (reenvia para a ApiAcal / Gemco) as 3 despesas de caixa da DM pagas pela Tesouraria que ficaram em
 * "Falha no processamento" com 6 tentativas (o processador automático não tenta mais):
 *   2351897 (despesa 2064525, R$ 237,60), 2352168 (2305599, R$ 102,50), 2352181 (2305608, R$ 248,40).
 * Rodar DEPOIS do sql/71 no Gemco: a SP_FIKON_CAIXA_DESPESA passa a responder NAO_INTEGRA para caixa marcado sem caixa
 * no Gemco (Tesouraria), a ApiAcal devolve sucesso e a pendência vira Processado, sem gravar nada no Gemco.
 * Mesmo padrão do 4_scratchpad-reprocessar-pendencias-vendas-002-004.js (revisado pelo Douglas em 15/12/2026).
 * Rode com APLICAR = false (só mostra o que seria enviado) e depois com true. Com true ENVIA para a ApiAcal.
 */
var APLICAR = false;

var CLASSE_CAIXA = -1890268208;            /* pendências de CAIXA da integração FIKON -> Gemco */
var STATUS_PENDENTE = -1896982979;         /* Pendente */
var STATUS_EM_PROCESSAMENTO = -1896953313; /* Em Processamento */
var STATUS_FALHA = -1896953311;            /* Falha no processamento */
var CHAVES = [2351897, 2352168, 2352181];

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
    if (integracao.num('CLASSE') !== CLASSE_CAIXA) {
        relatorio.pulados.push(chave + ': classe diferente da esperada');
        continue;
    }
    if (statusAtual !== STATUS_PENDENTE && statusAtual !== STATUS_FALHA) {
        relatorio.pulados.push(chave + ': status ' + statusAtual + ' (só reprocessa Pendente ou Falha no processamento)');
        continue;
    }
    if (integracao.str('DADOSPEDIDO').indexOf('"evento":"CAIXA_DESPESA"') < 0) {
        relatorio.pulados.push(chave + ': DADOSPEDIDO não é de CAIXA_DESPESA');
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
