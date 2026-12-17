var database = require('@nginstack/engine/context/database');
var classes = require('@nginstack/engine/context/classes.js');
var DBKey = require('@nginstack/engine/lib/dbkey/DBKey');
var queryUtilities = require('@nginstack/engine/lib/database/QueryUtilities').getInstance();

/*
 * ACAL - apaga as cópias repetidas de "Código Antigo" (tabela CODIGO, classe -1897036323) no mesmo produto.
 * Levantamento de 14/12/2026: 242 códigos gravados duas vezes no mesmo produto, todos pelo script do Scratchpad
 * rodado duas vezes em 25/11/2026 (ilog). Ex.: 7897079065589 no produto 489300 (chaves 2111982 e 2112371).
 * A limpeza de 11/12 (limpeza_codigos_barras_acal.js) só tratou GTIN 12/13/14 e código de embalagem.
 * Regra: mesmo produto (MAE) + mesma classe Código Antigo + mesmo texto do código -> fica a menor
 * chave, apaga as outras. Por segurança só apaga cópia criada na faixa daquele script (chave entre
 * CHAVE_MIN e CHAVE_MAX); fora da faixa aparece em "pulados".
 * 1º passo: percorre o cache de Códigos de Recurso (só leitura, estado restaurado). 2º passo: DataSet próprio por
 * chaves, confere de novo no registro do banco e grava numa única transação (applyUpdates).
 * Rode com APLICAR = false, confira o relatório e só depois troque para true.
 * Revisado pelo Douglas em 14/12/2026 (texto exato, sem MAE vazio, trava de 242).
 */
var APLICAR = false;
var CLASSE_CODIGO_ANTIGO = -1897036323; /* Códigos / Recurso / Código Antigo */
var CHAVE_MIN = 2111900;  /* faixa do script de 25/11/2026 */
var CHAVE_MAX = 2112800;
var EXEMPLOS = 30;

/* Texto exato do código, só sem espaços nas pontas (as cópias do script de 25/11 têm o mesmo texto). */
function codigoSemEspacos(texto) {
    var valor = '';
    if (texto) {
        valor = String(texto).trim();
    }
    return valor;
}

var relatorio = {
    aplicar: APLICAR,
    codigosAntigosLidos: 0,
    gruposRepetidos: 0,
    aApagar: 0,
    apagados: 0,
    pulados: [],
    versao: null,
    exemplos: []
};

/* 1º passo: agrupa por produto + número (cache só lido; estado restaurado). */
var grupos = {}; /* 'mae|numero' -> [ { chave, codigo } ] */
var codigosCache = classes.getCachedDataSet(-1897047986 /* Códigos de Recurso */);
var estadoCodigos = codigosCache.backupState();
try {
    for (codigosCache.first(); !codigosCache.eof; codigosCache.next()) {
        if (codigosCache.num('CLASSE') !== CLASSE_CODIGO_ANTIGO) {
            continue;
        }
        if (codigosCache.num('MAE') === 0) {
            continue; /* código sem produto não entra */
        }
        var numero = codigoSemEspacos(codigosCache.str('CODIGO'));
        if (numero === '') {
            continue;
        }
        relatorio.codigosAntigosLidos++;
        var chaveGrupo = codigosCache.num('MAE') + '|' + numero;
        if (!grupos[chaveGrupo]) {
            grupos[chaveGrupo] = [];
        }
        grupos[chaveGrupo].push({ chave: codigosCache.num('CHAVE'), codigo: codigosCache.str('CODIGO') });
    }
} finally {
    codigosCache.restoreState(estadoCodigos);
}

var aApagar = {};
var chavesAApagar = [];
Object.keys(grupos).forEach(function (chaveGrupo) {
    var registros = grupos[chaveGrupo];
    if (registros.length < 2) {
        return;
    }
    relatorio.gruposRepetidos++;
    registros.sort(function (primeiro, segundo) {
        return primeiro.chave - segundo.chave;
    });
    var manter = registros[0];
    for (var posicao = 1; posicao < registros.length; posicao++) {
        var copia = registros[posicao];
        if (copia.chave < CHAVE_MIN || copia.chave > CHAVE_MAX) {
            relatorio.pulados.push(chaveGrupo + ': cópia ' + copia.chave + ' fora da faixa do script de 25/11 (mantida)');
            continue;
        }
        aApagar[copia.chave] = manter.chave;
        chavesAApagar.push(copia.chave);
        if (relatorio.exemplos.length < EXEMPLOS) {
            var mae = Number(chaveGrupo.split('|')[0]);
            relatorio.exemplos.push(copia.codigo + ' | produto ' + DBKey.from(mae).str('CODIGO') + ' | apaga ' +
                copia.chave + ' | mantém ' + manter.chave);
        }
    }
});
relatorio.aApagar = chavesAApagar.length;

/* Trava: só grava se achar exatamente o que o levantamento achou. */
var TOTAL_ESPERADO = 242;
if (APLICAR && chavesAApagar.length !== TOTAL_ESPERADO) {
    throw new Error('Esperava ' + TOTAL_ESPERADO + ' cópias, achou ' + chavesAApagar.length + '. Nada foi gravado.');
}

/* 2º passo: exclusão (só com APLICAR = true). */
if (APLICAR && chavesAApagar.length > 0) {
    var chavesCarregar = [];
    chavesAApagar.forEach(function (chaveCopia) {
        chavesCarregar.push(chaveCopia);
        chavesCarregar.push(aApagar[chaveCopia]);
    });
    var ds = database.query(
        'select * from CODIGO ' + queryUtilities.clauseWhereOfKeys('where', 'CHAVE', chavesCarregar)
    );
    /* confere no banco: a cópia e o registro a manter existem, mesmo produto, mesma classe, mesmo número */
    var noBanco = {};
    for (ds.first(); !ds.eof; ds.next()) {
        noBanco[ds.num('CHAVE')] = { mae: ds.num('MAE'), classe: ds.num('CLASSE'), numero: codigoSemEspacos(ds.str('CODIGO')) };
    }
    var confirmados = {};
    chavesAApagar.forEach(function (chaveCopia) {
        var copia = noBanco[chaveCopia];
        var manter = noBanco[aApagar[chaveCopia]];
        if (!copia || !manter) {
            relatorio.pulados.push('cópia ' + chaveCopia + ': ela ou o registro a manter não existe mais no banco');
            return;
        }
        if (copia.mae !== manter.mae || copia.classe !== CLASSE_CODIGO_ANTIGO || manter.classe !== CLASSE_CODIGO_ANTIGO ||
                copia.numero !== manter.numero) {
            relatorio.pulados.push('cópia ' + chaveCopia + ': não confere mais com o registro a manter');
            return;
        }
        confirmados[chaveCopia] = true;
    });
    var apagadosNoDataSet = 0;
    ds.first();
    while (!ds.eof) {
        if (confirmados[ds.num('CHAVE')]) {
            ds.del();
            apagadosNoDataSet++;
        } else {
            ds.next();
        }
    }
    if (apagadosNoDataSet > 0) {
        relatorio.versao = database.applyUpdates([ds]);
        relatorio.apagados = apagadosNoDataSet;
    }
} else if (!APLICAR) {
    relatorio.observacao = 'SIMULAÇÃO: nada foi gravado';
}

JSON.stringify(relatorio, null, 2);
