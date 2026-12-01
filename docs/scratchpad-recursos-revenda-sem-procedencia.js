/*
 * SCRATCHPAD - SOMENTE LEITURA (não grava nada).
 * Recursos da classe "Produtos para Revenda" (e subclasses) sem procedência (RECURSO.PROCEDENCI).
 * "Sem procedência" = campo nulo ou 0. Também mostra a distribuição das procedências preenchidas,
 * para achar valor que não é uma chave válida do cadastro de Procedências (-2007677000).
 */
var DBKey = require('@nginstack/engine/lib/dbkey/DBKey');
var queryUtilities = require('@nginstack/engine/lib/database/QueryUtilities').getInstance();

var CLASSE_REVENDA = -1897000381; /* Produtos para Revenda */
var MAX_LISTA = 200;               /* quantos recursos sem procedência listar */

function nomeDe(chave) {
    if (!chave) {
        return null;
    }
    try {
        var k = DBKey.from(chave);
        return k.str('iName') || k.str('NOME');
    } catch (e) {
        return null; /* chave não existe no cache */
    }
}

/* 1) Classes de recurso com totais; filtra as que são "Produtos para Revenda" ou descendentes. */
var porClasse = database.query(
    'select CLASSE, count(*) as QTD,' +
    ' sum(case when PROCEDENCI is null then 1 else 0 end) as NULOS,' +
    ' sum(case when PROCEDENCI = 0 then 1 else 0 end) as ZERADOS' +
    ' from RECURSO group by CLASSE'
);
var classesRevenda = [];
var resumoClasses = [];
var total = 0;
var totalNulos = 0;
var totalZerados = 0;
for (porClasse.first(); !porClasse.eof; porClasse.next()) {
    var cl = porClasse.num('CLASSE');
    if (!(cl === CLASSE_REVENDA || classes.isChildOf(cl, CLASSE_REVENDA))) {
        continue;
    }
    classesRevenda.push(cl);
    total += porClasse.num('QTD');
    totalNulos += porClasse.num('NULOS');
    totalZerados += porClasse.num('ZERADOS');
    resumoClasses.push({
        classe: cl,
        nome: nomeDe(cl),
        recursos: porClasse.num('QTD'),
        semProcedencia: porClasse.num('NULOS') + porClasse.num('ZERADOS')
    });
}
resumoClasses.sort(function (a, b) {
    return b.semProcedencia - a.semProcedencia;
});

if (!classesRevenda.length) {
    throw new Error('Nenhum recurso encontrado na classe ' + CLASSE_REVENDA + ' ou subclasses.');
}

/* 2) Distribuição das procedências preenchidas (valor sem nome = chave inválida/inexistente). */
var porProc = database.query(
    'select PROCEDENCI, count(*) as QTD from RECURSO' +
    ' where PROCEDENCI is not null and PROCEDENCI <> 0' +
    queryUtilities.clauseWhereOfKeys('and', 'CLASSE', classesRevenda) +
    ' group by PROCEDENCI'
);
var procedencias = [];
for (porProc.first(); !porProc.eof; porProc.next()) {
    var p = porProc.num('PROCEDENCI');
    var nomeProc = nomeDe(p);
    procedencias.push({
        procedencia: p,
        nome: nomeProc,
        chaveValida: !!nomeProc,
        recursos: porProc.num('QTD')
    });
}

/* 3) Lista dos recursos sem procedência. */
var sem = database.query(
    'select CHAVE, CODIGO, NOME, CLASSE,' +
    " case when PROCEDENCI is null then 'nulo' else '0' end as SITUACAO" +
    ' from RECURSO' +
    ' where (PROCEDENCI is null or PROCEDENCI = 0)' +
    queryUtilities.clauseWhereOfKeys('and', 'CLASSE', classesRevenda) +
    ' order by CODIGO'
);
var lista = [];
for (sem.first(); !sem.eof && lista.length < MAX_LISTA; sem.next()) {
    lista.push({
        chave: sem.num('CHAVE'),
        codigo: sem.str('CODIGO'),
        nome: sem.str('NOME'),
        classe: nomeDe(sem.num('CLASSE')),
        procedencia: sem.str('SITUACAO')
    });
}

JSON.stringify({
    totalRecursosRevenda: total,
    semProcedencia: totalNulos + totalZerados,
    semProcedenciaNulo: totalNulos,
    semProcedenciaZero: totalZerados,
    procedenciasPreenchidas: procedencias,
    porClasse: resumoClasses,
    listados: lista.length + ' de ' + (totalNulos + totalZerados) + ' (MAX_LISTA = ' + MAX_LISTA + ')',
    recursosSemProcedencia: lista
}, null, 2);
