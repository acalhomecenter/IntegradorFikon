var database = require('@nginstack/engine/context/database');
var queryUtilities = require('@nginstack/engine/lib/database/QueryUtilities').getInstance();

/*
 * ACAL - descarta duas pendências da integração FIKON -> Gemco (tabela INTEGRACAO) que esgotaram as tentativas
 * e ficaram "Pendente" desde 18/11/2026:
 *   2053058 - VENDA 002 (U05): o cupom 2/U05 de 18/11 já está gravado e ativo no Gemco (MOV_SAIDA, filial 15).
 *   2053655 - VENDA 004 (série 6): nota cancelada na FIKON; decidido em 15/12/2026 não gravar no Gemco.
 * Só troca o STATUS de Pendente para Descartado e acrescenta uma observação. Não mexe em mais nada.
 * Confere cada registro no banco (classe, status Pendente e número da venda) antes de alterar.
 * Rode com APLICAR = false, confira o relatório e só depois troque para true.
 */
var APLICAR = false;

var CLASSE_VENDA = -1890268408;          /* pendências de VENDA da integração FIKON -> Gemco */
var STATUS_PENDENTE = -1896982979;       /* Pendente */
var STATUS_DESCARTADO = -1896953301;     /* Descartado */
var PENDENCIAS = {
    2053058: '000000002',
    2053655: '000000004'
};
var MOTIVO = {
    2053058: 'cupom 2/U05 de 18/11/2026 já gravado e ativo no Gemco',
    2053655: 'nota cancelada na FIKON; decidido não gravar no Gemco'
};

var relatorio = { aplicar: APLICAR, encontrados: 0, descartados: 0, pulados: [], versao: null, registros: [] };
var chaves = Object.keys(PENDENCIAS).map(function (chave) {
    return Number(chave);
});

var ds = database.query('select * from INTEGRACAO ' + queryUtilities.clauseWhereOfKeys('where', 'CHAVE', chaves));
var alterados = 0;
for (ds.first(); !ds.eof; ds.next()) {
    relatorio.encontrados++;
    var chave = ds.num('CHAVE');
    var numero = PENDENCIAS[chave];
    var observacao = ds.str('OBSERVACAO');
    var descricao = chave + ' (venda ' + numero + ')';
    if (ds.num('CLASSE') !== CLASSE_VENDA) {
        relatorio.pulados.push(descricao + ': classe diferente da esperada');
        continue;
    }
    if (ds.num('STATUS') !== STATUS_PENDENTE) {
        relatorio.pulados.push(descricao + ': não está mais Pendente (status ' + ds.num('STATUS') + ')');
        continue;
    }
    if (ds.str('DADOSPEDIDO').indexOf('"evento":"VENDA"') < 0 || observacao.indexOf('"Numero":"' + numero + '"') < 0) {
        relatorio.pulados.push(descricao + ': o registro não é da venda ' + numero);
        continue;
    }
    relatorio.registros.push(descricao + ' -> Descartado: ' + MOTIVO[chave]);
    if (APLICAR) {
        ds.edit();
        ds.setField('STATUS', STATUS_DESCARTADO);
        ds.setField('OBSERVACAO', 'Descartado manualmente em 15/12/2026: ' + MOTIVO[chave] + '.\r\n' + observacao);
        ds.post();
        alterados++;
    }
}

if (APLICAR && alterados > 0) {
    relatorio.versao = database.applyUpdates([ds]);
    relatorio.descartados = alterados;
} else if (!APLICAR) {
    relatorio.observacao = 'SIMULAÇÃO: nada foi gravado';
}

JSON.stringify(relatorio, null, 2);
