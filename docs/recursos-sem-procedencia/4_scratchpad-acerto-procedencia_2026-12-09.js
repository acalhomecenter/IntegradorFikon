/*
 * SCRATCHPAD - ACERTO DA PROCEDÊNCIA (base ACAL). GRAVA quando SIMULAR = false. Versão de 09/12/2026.
 * Preenche a procedência dos 169 recursos que estão sem ela, com o código fiscal que o Gemco usa para o
 * produto (SP_FIKON_INSERT/ALTER_PRODUTOS: CODICMS 4 -> '2', demais -> '0'), conferido no Gemco em 09/12/2026
 * (16 com '2' e 153 com '0'). Mesmo código da versão revisada pelo Douglas; só a lista foi atualizada.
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

/* Código do recurso na FIKON -> código fiscal da procedência (CODTABFISC), conferido no Gemco em 09/12/2026. */
var PROCEDENCIA_2 =
    '170574,337007,414166,436472,436489,444309,470698,479516,849982,915250,939997,940030,940047,940054,' +
    '940108,946681';
var PROCEDENCIA_0 =
    '170512,170635,202268,207317,232258,232791,250207,250214,251884,261708,264907,272469,274661,303149,' +
    '324823,338509,338653,346405,355636,377386,385114,392808,393546,399692,405270,414449,414753,430708,' +
    '430760,436427,436441,448512,449588,449960,451321,451345,451376,452939,458696-DUP,458801,467346,472333,' +
    '484107,514019,546638-DUP,547826,575188,575317,591119,596930,597708,597715,597722,597739,597760,597777,' +
    '597784,597791,597807,608602,619790,620444,620451,620468,620543,620550,620765,620772,622295,622301,' +
    '624459,668187-DUP,678056,687447,687454,709422,715911,715959,721608,722889,722902,722933,723961,723978,' +
    '724180,736459,736510,737326,737579,737593,741149,750493,762366,763080,764513,765015,765244,767545,' +
    '775199,776745,783095,783132,783231,783286,783330,786249,807159,807906,818414,818575,822183,822220,' +
    '822411,823685,835039,857222,865111,865838,882774,886680,887526,893800,894708,894715,900997,905565,' +
    '938761,950961,950978,950992,951005,951029,951036,951180,951197,951203,951210,951234,951241,951258,' +
    '951265,951272,951289,951821,960014,979504,984195,985505,985512,987257,993685,998994,999007';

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
        versao = database.applyUpdates([ds]); /* 169 linhas: uma transação só, tudo ou nada */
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