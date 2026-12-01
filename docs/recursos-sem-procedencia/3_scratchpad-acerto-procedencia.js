/*
 * SCRATCHPAD - ACERTO DA PROCEDÊNCIA (base ACAL). GRAVA quando SIMULAR = false.
 * Preenche a procedência dos 170 recursos que estão sem ela, com o código fiscal que o Gemco usa para o
 * produto (SP_FIKON_INSERT/ALTER_PRODUTOS: CODICMS 4 -> '2', demais -> '0'), conferido no Gemco em 26/11/2026.
 * Os códigos '-DUP' foram cruzados pelo código do Gemco sem o sufixo.
 *
 * Regras:
 *  - só mexe em recurso que continua SEM procedência (se alguém já preencheu, não sobrescreve);
 *  - código que não existir na FIKON ou procedência fiscal inexistente: só aparece no relatório;
 *  - grava num DataSet próprio (não edita o cache) e numa única gravação.
 * Rode primeiro com SIMULAR = true, confira o relatório e só depois troque para false.
 */
var SIMULAR = true;

/* Código do recurso na FIKON -> código fiscal da procedência (CODTABFISC). */
var PROCEDENCIA_2 = '849982,939997,940030,940047,940054,940108,337007,170574,414166,436472,436489,444309,470698,479516,946681,915250';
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
PROCEDENCIA_2.split(',').forEach(function (c) { mapa[c] = '2'; });
PROCEDENCIA_0.split(',').forEach(function (c) { mapa[c] = '0'; });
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
var semProcedenciaFiscal = [];
var estadoRec = recursos.backupState();
try {
    recursos.indexFieldNames = 'CODIGO';
    codigos.forEach(function (codigo) {
        if (!recursos.find(codigo)) {
            naoEncontrados.push(codigo);
            return;
        }
        if (recursos.num('PROCEDENCI')) {
            jaTinham.push(codigo);
            return;
        }
        var chaveProcedencia = chavePorCodTabFisc[mapa[codigo]];
        if (!chaveProcedencia) {
            semProcedenciaFiscal.push(codigo + ' (' + mapa[codigo] + ')');
            return;
        }
        alvos.push({
            chave: recursos.num('CHAVE'),
            codigo: codigo,
            codTabFisc: mapa[codigo],
            chaveProcedencia: chaveProcedencia
        });
    });
} finally {
    recursos.restoreState(estadoRec);
}

/* Grava num DataSet próprio, carregado do banco só com os registros a alterar. */
var versao = null;
var gravados = 0;
if (alvos.length) {
    var porChave = {};
    alvos.forEach(function (a) { porChave[a.chave] = a; });

    var ds = database.query(
        'select CHAVE, PROCEDENCI from RECURSO where CHAVE in (' + Object.keys(porChave).join(',') + ')'
    );
    for (ds.first(); !ds.eof; ds.next()) {
        if (ds.num('PROCEDENCI')) {
            continue; /* preenchido entre a leitura do cache e agora */
        }
        ds.edit();
        ds.setField('PROCEDENCI', porChave[ds.num('CHAVE')].chaveProcedencia);
        ds.post();
        gravados++;
    }
    if (!SIMULAR && gravados) {
        versao = database.applyUpdates(ds);
    }
}

var resumo = { '0': 0, '2': 0 };
alvos.forEach(function (a) { resumo[a.codTabFisc]++; });

JSON.stringify({
    simulacao: SIMULAR,
    codigosNaLista: codigos.length,
    aAcertar: alvos.length,
    aAcertarPorProcedencia: resumo,
    gravados: SIMULAR ? 0 : gravados,
    versaoGravada: versao,
    naoEncontradosNaFikon: naoEncontrados,
    jaTinhamProcedencia: jaTinham,
    procedenciaFiscalInexistente: semProcedenciaFiscal
}, null, 2);
