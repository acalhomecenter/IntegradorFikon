/*
 * SCRATCHPAD - ACERTO DA PROCEDÊNCIA (base ACAL). GRAVA quando SIMULAR = false. Versão revisada.
 * Preenche a procedência dos 170 recursos que estão sem ela, com o código fiscal que o Gemco usa para o
 * produto (SP_FIKON_INSERT/ALTER_PRODUTOS: CODICMS 4 -> '2', demais -> '0'), conferido no Gemco em 26/11/2026.
 * Os códigos '-DUP' foram cruzados pelo código do Gemco sem o sufixo.
 *
 * Regras:
 *  - só mexe em recurso que continua SEM procedência (se alguém já preencheu, não sobrescreve);
 *  - código que não existir na FIKON, código repetido no cadastro, código nas duas listas ou procedência
 *    fiscal inexistente: só aparece no relatório;
 *  - localiza pelo cache (somente leitura, estado restaurado); grava num DataSet próprio carregado com
 *    "select *" pelas chaves (mesmo padrão do AcalRecursoService.atualizarRecurso), numa única transação.
 * Rode primeiro com SIMULAR = true, confira o relatório e só depois troque para false.
 * Depois de gravar, rode de novo o scratchpad de levantamento: o esperado é 0 recurso sem procedência
 * (ou só os que aparecerem aqui no relatório).
 */
var queryUtilities = require('@nginstack/engine/lib/database/QueryUtilities').getInstance();

var SIMULAR = true;

/* Código do recurso na FIKON -> código fiscal da procedência (CODTABFISC). */var PROCEDENCIA_2 = '849982,939997,940030,940047,940054,940108,337007,170574,414166,436472,436489,444309,470698,479516,946681,915250';
var PROCEDENCIA_0 = '458696-DUP,484107,767545,835039,865111,865838,887526,392808,514019,608602,764513,338653,765244,776745,' +
    '783095,783132,998994,999007,546638-DUP,763080,765015,783231,818414,882774,993685,405270,232258,232791,250214,251884,' +
    '261708,272469,324823,338509,346405,377386,385114,393546,399692,430708,430760,472333,575188,575317,596930,709422,722889,' +
    '722902,722933,750493,775199,807906,818575,823685,960014,170512,170635,202268,264907,355636,436441,448512,449588,449960,' +
    '451321,451345,451376,452939,458801,467346,597708,597722,597739,597777,597784,597791,597807,622295,622301,624459,678056,' +
    '687447,721608,722582,723961,723978,724180,736459,741149,783286,886680,938761,950961,950978,950992,951005,951036,951180,' +
    '951197,951203,951210,951258,951265,951272,951289,951821,987257,894708,894715,620444,620451,620468,620550,620765,620772,' +
    '715911,715959,822183,822411,900997,979504,668187-DUP,984195,985505,736510,737579,737593,857222,762366,250207,274661,' +
    '547826,591119,807159,207317,303149,414449,414753,436427,597715,597760,619790,687454,951029,951234,951241,783330,893800,' +
    '786249,620543,822220,905565,985512,737326';

var mapa = {};
var nasDuasListas = [];
PROCEDENCIA_2.split(',').forEach(function (c) { mapa[c.trim()] = '2'; });
PROCEDENCIA_0.split(',').forEach(function (c) {
    c = c.trim();
    if (mapa[c] === '2') {
        nasDuasListas.push(c);
    }
    mapa[c] = '0';
});
nasDuasListas.forEach(function (c) { delete mapa[c]; }); /* ambíguo: não grava */
var codigos = Object.keys(mapa);

/* Chave da procedência pelo código fiscal (cache restaurado). */
var procedencias = classes.getCachedDataSet(-2007677000 /* Códigos de procedência */);
var chavePorCodTabFisc = {};
var estadoProc = procedencias.backupState();
try {
    for (procedencias.first(); !procedencias.eof; procedencias.next()) {
        chavePorCodTabFisc[procedencias.str('CODTABFISC')] = procedencias.num('CHAVE');
    }
} finally {
    procedencias.restoreState(estadoProc);
}

/* Localiza cada recurso pelo código no cache (só leitura, estado restaurado). */
var recursos = classes.getCachedDataSet(-1897050565 /* Materiais e Produtos */);
var alvos = [];      /* { chave, codigo, codTabFisc, chaveProcedencia } */
var naoEncontrados = [];
var jaTinham = [];
var codigoRepetidoNoCadastro = [];
var semProcedenciaFiscal = [];
var estadoRec = recursos.backupState();
try {
    recursos.indexFieldNames = 'CODIGO';
    codigos.forEach(function (codigo) {
        if (!recursos.find(codigo)) {
            naoEncontrados.push(codigo);
            return;
        }
        var chaves = [];
        var temProcedencia = false;
        while (!recursos.eof && recursos.str('CODIGO') === codigo) {
            chaves.push(recursos.num('CHAVE'));
            if (recursos.num('PROCEDENCI')) {
                temProcedencia = true;
            }
            recursos.next();
        }
        if (chaves.length > 1) {
            codigoRepetidoNoCadastro.push(codigo + ' (chaves ' + chaves.join(', ') + ')');
            return;
        }
        if (temProcedencia) {
            jaTinham.push(codigo);
            return;
        }
        var chaveProcedencia = chavePorCodTabFisc[mapa[codigo]];
        if (!chaveProcedencia) {
            semProcedenciaFiscal.push(codigo + ' (' + mapa[codigo] + ')');
            return;
        }
        alvos.push({
            chave: chaves[0],
            codigo: codigo,
            codTabFisc: mapa[codigo],
            chaveProcedencia: chaveProcedencia
        });
    });
} finally {
    recursos.restoreState(estadoRec);
}

/* Grava num DataSet próprio, carregado do banco só com os registros a alterar (não toca no cache). */
var versao = null;
var alterados = [];
var preenchidosNoIntervalo = [];
if (alvos.length) {
    var porChave = {};
    alvos.forEach(function (a) { porChave[a.chave] = a; });

    var ds = database.query(
        'select * from RECURSO ' +
        queryUtilities.clauseWhereOfKeys('where', 'CHAVE', Object.keys(porChave).map(Number))
    );
    for (ds.first(); !ds.eof; ds.next()) {
        var alvo = porChave[ds.num('CHAVE')];
        if (ds.num('PROCEDENCI')) {
            preenchidosNoIntervalo.push(alvo.codigo); /* preenchido entre a leitura do cache e agora */
            continue;
        }
        ds.edit();
        ds.setField('PROCEDENCI', alvo.chaveProcedencia);
        ds.post();
        alterados.push(alvo.codigo + ' -> ' + alvo.codTabFisc);
    }
    if (!SIMULAR && alterados.length) {
        versao = database.applyUpdates([ds]); /* 170 linhas: uma transação só, tudo ou nada */
    }
}

var resumo = { '0': 0, '2': 0 };
alvos.forEach(function (a) { resumo[a.codTabFisc]++; });

JSON.stringify({
    simulacao: SIMULAR,
    codigosNaLista: codigos.length + nasDuasListas.length,
    aAcertar: alvos.length,
    aAcertarPorProcedencia: resumo,
    alteradosNoDataSet: alterados.length,
    gravados: SIMULAR ? 0 : alterados.length,
    versaoGravada: versao,
    naoEncontradosNaFikon: naoEncontrados,
    jaTinhamProcedencia: jaTinham,
    preenchidosEntreCacheEBanco: preenchidosNoIntervalo,
    codigoRepetidoNoCadastro: codigoRepetidoNoCadastro,
    codigoNasDuasListas: nasDuasListas,
    procedenciaFiscalInexistente: semProcedenciaFiscal,
    alteracoes: alterados
}, null, 2);