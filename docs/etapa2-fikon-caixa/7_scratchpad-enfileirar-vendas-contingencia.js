/* global MonitorVendasGemco, ConstGemcoIntegracao */
var database = require('@nginstack/engine/context/database');
var dbCache = require('@nginstack/engine/context/dbCache');
var queryUtilities = require('@nginstack/engine/lib/database/QueryUtilities').getInstance();
__includeOnce(-1890268410); /* MonitorVendasGemco.ijs */

/*
 * ACAL - coloca na fila FIKON -> Gemco (INTEGRACAO, classe Exportação Gemco Vendas) as vendas da DM com NFC-e
 * "Enviada com Sucesso após Contingência" que o monitor de vendas não pegou:
 *   2045503 - NFC-e 103/U05 de 25/11/2026
 *   2045530 - NFC-e 105/U05 de 25/11/2026
 *   2249556 - NFC-e 143/U06 de 14/12/2026
 * Lê os itens com as mesmas colunas e filtros do monitor (sem itens cancelados, operação cancelada ou devolução)
 * e monta o DADOSPEDIDO com o próprio internoPreparaJsonPedido do monitor.
 * ATENÇÃO: enquanto a ApiAcal/sql/66 não estiverem em produção, o cupom entra no Gemco com a data do envio.
 * Rode com APLICAR = false (mostra o que seria incluído) e depois com true.
 * Revisado pelo Douglas em 16/12/2026.
 */
var APLICAR = false;

var CHCRIACOES = [2045503, 2045530, 2249556];
var STATUS_PENDENTE = -1896982979;        /* Pendente */
var ACAO_ALTERADO = -1898145929;          /* Registro alterado (o monitor grava sempre esta) */
var STATUS_NFCE_AUTORIZADA = [
    -1894641856, /* Enviada com Sucesso */
    -1897023758  /* Enviada com Sucesso após Contingência */
];

var monitor = new MonitorVendasGemco();
var classeIntegracao = monitor.getClasseIntegracao();
var relatorio = { aplicar: APLICAR, classeIntegracao: classeIntegracao, incluidos: [], pulados: [], versao: null };

// Mesma deduplicação do _verificaAlteracaoAssinatura: fila antiga e fila de vendas.
var existentes = database.query('select CRPEDIDO, DADOSPEDIDO from INTEGRACAO ' +
    queryUtilities.clauseWhereOfKeys('where', 'CLASSE', [
        ConstGemcoIntegracao.Integracao.EXPORTACAO_EVENTOS,
        classeIntegracao
    ]) +
    queryUtilities.clauseWhereOfKeys('and', 'CRPEDIDO', CHCRIACOES));
var jaNaFila = {};
for (existentes.first(); !existentes.eof; existentes.next()) {
    if (existentes.str('DADOSPEDIDO').indexOf('"evento":"VENDA"') >= 0) {
        jaNaFila[existentes.num('CRPEDIDO')] = true;
    }
}

// Mesmas colunas e filtros do internoPreparaSqlPedidos para este monitor.
var colunas = monitor.getColunasPedido().map(function (coluna) {
    return 'p.' + coluna;
}).join(', ');
var itensVenda = database.query('select ' + colunas + ' from PEDIDO p ' +
    queryUtilities.clauseWhereOfKeys('where', 'p.CHCRIACAO', CHCRIACOES) +
    queryUtilities.clauseWhereOfKeys('and', 'p.STATUSNFE', STATUS_NFCE_AUTORIZADA) +
    " and p.BAIXAAUTOM = 'S' and p.CHDEVOLUC is null and p.CANCELAMEN is null" +
    " and (p.OPERACAOCANCELADA is null or p.OPERACAOCANCELADA <> 'S')" +
    ' and p.APROVACAO is not null and p.CANCELAMENSALDO is null');
itensVenda.indexFieldNames = 'CHCRIACAO';

var fila = dbCache.newTableStructure('INTEGRACAO');
fila.insertWithKey = true;
CHCRIACOES.forEach(function (chCriacao) {
    if (jaNaFila[chCriacao]) {
        relatorio.pulados.push(chCriacao + ': já tem VENDA na fila');
        return;
    }
    if (!itensVenda.find(chCriacao)) {
        relatorio.pulados.push(chCriacao + ': sem itens válidos (cancelada, devolvida ou NFC-e não autorizada)');
        return;
    }
    var dados;
    try {
        dados = monitor.internoPreparaJsonPedido({ pedido: itensVenda, titulos: null });
    } catch (erro) {
        relatorio.pulados.push(chCriacao + ': erro ao montar o JSON: ' + erro.message);
        return;
    }
    if (!dados || dados.indexOf('"evento":"VENDA"') < 0) {
        relatorio.pulados.push(chCriacao + ': o JSON não é de VENDA: ' + String(dados).substring(0, 120));
        return;
    }
    relatorio.incluidos.push(chCriacao + ': ' + dados);
    if (APLICAR) {
        fila.append();
        fila.setField('CLASSE', classeIntegracao);
        fila.setField('ACAO', ACAO_ALTERADO);
        fila.setField('CRPEDIDO', chCriacao);
        fila.setField('DATAINCLUSAO', dbCache.dbDate);
        fila.setField('HORAINCLUSAO', dbCache.dbDate.toString('hh:nn:ss'));
        fila.setField('DADOSPEDIDO', dados);
        fila.setField('STATUS', STATUS_PENDENTE);
        fila.post();
    }
});

if (APLICAR && !fila.isEmpty) {
    relatorio.versao = database.applyUpdates([fila]);
} else if (!APLICAR) {
    relatorio.observacao = 'SIMULAÇÃO: nada foi gravado';
}

JSON.stringify(relatorio, null, 2);
