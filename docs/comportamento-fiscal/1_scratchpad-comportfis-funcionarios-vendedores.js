var database = require('@nginstack/engine/context/database');
var classes = require('@nginstack/engine/context/classes.js');
var queryUtilities = require('@nginstack/engine/lib/database/QueryUtilities').getInstance();

/*
 * ACAL - preenche o Comportamento Fiscal (ENTIDADE.COMPORTFIS) como "Não Contribuinte" nos Funcionários e
 * Vendedores que estão com o campo vazio. Levantamento de 14/12/2026: 17 funcionários (de 32) e 11 vendedores
 * (de 69) sem comportamento fiscal; os demais já estão como "Não Contribuinte".
 * Só mexe em quem está VAZIO: quem já tem comportamento fiscal não é alterado.
 * 1º passo: percorre o cache das duas classes (só leitura, estado restaurado) e separa os vazios.
 * 2º passo: grava num DataSet próprio carregado pelas chaves (select * + clauseWhereOfKeys), confere de novo no
 * registro do banco e grava numa única transação (applyUpdates). Mesmo padrão dos scripts de limpeza de telefone.
 * Rode com APLICAR = false, confira o relatório e só depois troque para true.
 */
var APLICAR = false;

var CLASSES = [
    -2007886900, /* Pessoas / Funcionários e Autônomos / Funcionários */
    -1897050521  /* Pessoas / Funcionários e Autônomos / Vendedores */
];
var CLASSE_COMPORTAMENTO_FISCAL = -1899999169; /* Comportamentos Fiscais */
var CHAVE_NAO_CONTRIBUINTE = -1899999164;      /* "Não Contribuinte" na ACAL */

var relatorio = {
    aplicar: APLICAR,
    comportamento: null,
    lidosNoCache: 0,
    aPreencher: 0,
    gravados: 0,
    jaPreenchidosNoBanco: 0,
    versao: null,
    pessoas: []
};

/* Confere a chave do "Não Contribuinte" no cache (só leitura). */
var comportamentos = classes.getCachedDataSet(CLASSE_COMPORTAMENTO_FISCAL);
var estadoComportamentos = comportamentos.backupState();
try {
    if (comportamentos.findKey(CHAVE_NAO_CONTRIBUINTE)) {
        relatorio.comportamento = CHAVE_NAO_CONTRIBUINTE + ' - ' + comportamentos.str('CODIGO') + ' - ' +
            comportamentos.str('NOME');
    }
} finally {
    comportamentos.restoreState(estadoComportamentos);
}

if (!relatorio.comportamento) {
    relatorio.erro = 'Comportamento fiscal ' + CHAVE_NAO_CONTRIBUINTE + ' não encontrado. Nada foi gravado.';
} else {
    /* 1º passo: candidatos pelo cache. */
    var chavesAlvo = [];
    for (var indiceClasse = 0; indiceClasse < CLASSES.length; indiceClasse++) {
        var pessoasCache = classes.getCachedDataSet(CLASSES[indiceClasse]);
        var estadoCache = pessoasCache.backupState();
        try {
            for (pessoasCache.first(); !pessoasCache.eof; pessoasCache.next()) {
                relatorio.lidosNoCache++;
                if (pessoasCache.num('COMPORTFIS')) {
                    continue;
                }
                chavesAlvo.push(pessoasCache.num('CHAVE'));
                relatorio.pessoas.push(pessoasCache.str('CODIGO') + ' - ' + pessoasCache.str('NOME') +
                    ' (chave ' + pessoasCache.num('CHAVE') + ')');
            }
        } finally {
            pessoasCache.restoreState(estadoCache);
        }
    }
    relatorio.aPreencher = chavesAlvo.length;

    /* 2º passo: gravação (só com APLICAR = true). */
    if (APLICAR && chavesAlvo.length > 0) {
        var ds = database.query(
            'select * from ENTIDADE ' + queryUtilities.clauseWhereOfKeys('where', 'CHAVE', chavesAlvo)
        );
        var alterados = 0;
        for (ds.first(); !ds.eof; ds.next()) {
            if (ds.num('COMPORTFIS')) {
                relatorio.jaPreenchidosNoBanco++; /* preenchido depois da leitura do cache */
                continue;
            }
            ds.edit();
            ds.setField('COMPORTFIS', CHAVE_NAO_CONTRIBUINTE);
            ds.post();
            alterados++;
        }
        if (alterados > 0) {
            relatorio.versao = database.applyUpdates([ds]);
            relatorio.gravados = alterados;
        } else {
            relatorio.observacao = 'Nenhum registro alterado: todos já estavam preenchidos no banco';
        }
    } else if (!APLICAR) {
        relatorio.observacao = 'SIMULAÇÃO: nada foi gravado';
    }
}

JSON.stringify(relatorio, null, 2);
