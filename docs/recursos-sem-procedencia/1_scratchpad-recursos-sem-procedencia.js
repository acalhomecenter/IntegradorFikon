/*
 * SCRATCHPAD - SOMENTE LEITURA (base ACAL). Não grava nada. Versão revisada.
 * Levanta os recursos (Materiais e Produtos) sem procedência para achar de onde vieram:
 *   - quantos são, por classe e por tipo de código (numérico = padrão do Gemco/IntegradorFikon);
 *   - se a tabela de procedências tem os códigos fiscais '0' e '2', que o IntegradorFikon manda;
 *   - uma amostra dos MAIS RECENTES (maior chave) com código, nome, classe e fornecedor principal.
 * Lê só pelo cache (RECURSO, TABELA e procedências têm cache: SQL nessas tabelas é proibido pela regra do time).
 * Todo cache percorrido tem o estado salvo e restaurado (backupState/restoreState), porque é compartilhado.
 */
var DBKey = require('@nginstack/engine/lib/dbkey/DBKey');

var AMOSTRA = 40;

function campo(chave, nomeCampo) {
    try {
        return chave ? DBKey.from(chave).str(nomeCampo) : null;
    } catch (e) {
        return '(sem cache)';
    }
}

/* Código só com dígitos (padrão do Gemco). Sem expressão regular: o parser do scratchpad recusou a regex. */
function soDigitos(texto) {
    if (!texto) {
        return false;
    }
    for (var i = 0; i < texto.length; i++) {
        var c = texto.charAt(i);
        if (c < '0' || c > '9') {
            return false;
        }
    }
    return true;
}

/* Percorre um DataSet de cache do início ao fim sem deixar o cursor/índice alterado. */
function percorreCache(ds, fn) {
    var estado = ds.backupState();
    try {
        for (ds.first(); !ds.eof; ds.next()) {
            fn(ds);
        }
    } finally {
        ds.restoreState(estado);
    }
}

/* 1) Procedências cadastradas (CODTABFISC é o que a integração usa para achar a procedência). */
var listaProcedencias = [];
percorreCache(classes.getCachedDataSet(-2007677000 /* Códigos de procedência */), function (ds) {
    listaProcedencias.push({
        chave: ds.num('CHAVE'),
        codigo: ds.str('CODIGO'),
        nome: ds.str('NOME'),
        codTabFisc: ds.str('CODTABFISC')
    });
});
var codTabFiscExistentes = listaProcedencias.map(function (p) { return p.codTabFisc; });

/* 2) Recursos sem procedência (o cache de Materiais e Produtos já traz as classes filhas). */
var total = 0;
var semProcedencia = 0;
var porClasse = {};
var nomesClasse = {};
var porTipoCodigo = { numerico: 0, outro: 0 };
var candidatos = [];
var todosCodigos = []; /* todos os códigos sem procedência, para cruzar com o Gemco */
var temVersaoNoCache = true;

percorreCache(classes.getCachedDataSet(-1897050565 /* Materiais e Produtos */), function (ds) {
    total++;
    if (ds.num('PROCEDENCI')) {
        return;
    }
    semProcedencia++;
    todosCodigos.push(ds.str('CODIGO'));

    var classe = ds.num('CLASSE');
    if (!(classe in nomesClasse)) {
        nomesClasse[classe] = campo(classe, 'iName') || String(classe);
    }
    porClasse[nomesClasse[classe]] = (porClasse[nomesClasse[classe]] || 0) + 1;

    var codigo = ds.str('CODIGO');
    if (soDigitos(codigo)) {
        porTipoCodigo.numerico++;
    } else {
        porTipoCodigo.outro++;
    }

    var versao = null;
    if (temVersaoNoCache) {
        try {
            versao = ds.num('VERSAO') || null;
        } catch (e) {
            temVersaoNoCache = false; /* campo fora do cache: não tenta de novo */
        }
    }

    candidatos.push({
        chave: ds.num('CHAVE'),
        codigo: codigo,
        nome: ds.str('NOME'),
        classe: nomesClasse[classe],
        clFiscal: ds.num('CLFISCAL'),
        versao: versao
    });
    /* Mantém só os mais recentes (maior chave), sem guardar milhares de linhas. */
    if (candidatos.length > AMOSTRA * 2) {
        candidatos.sort(function (a, b) { return b.chave - a.chave; });
        candidatos.length = AMOSTRA;
    }
});

candidatos.sort(function (a, b) { return b.chave - a.chave; });
var amostra = candidatos.slice(0, AMOSTRA).map(function (a) {
    a.classeFiscal = campo(a.clFiscal, 'CODIGO');
    delete a.clFiscal;
    return a;
});

/* 3) Fornecedor principal da amostra (o Portal do Fornecedor grava o fornecedor da requisição como principal). */
if (amostra.length) {
    var fornecedores = classes.getCachedDataSet(-1897054194 /* Recursos por Fornecedor */);
    var estado = fornecedores.backupState();
    try {
        fornecedores.indexFieldNames = 'RECURSO';
        amostra.forEach(function (a) {
            a.fornecedor = null;
            a.fornecedorEhPrincipal = false;
            if (fornecedores.find(a.chave)) {
                while (!fornecedores.eof && fornecedores.num('RECURSO') === a.chave) {
                    var principal = fornecedores.str('FORNECPRINCIPAL') === 'T';
                    if (!a.fornecedor || (principal && !a.fornecedorEhPrincipal)) {
                        a.fornecedor = campo(fornecedores.num('FORNECEDOR'), 'NOME');
                        a.fornecedorEhPrincipal = principal;
                    }
                    fornecedores.next();
                }
            }
        });
    } finally {
        fornecedores.restoreState(estado);
    }
}

JSON.stringify({
    totalRecursos: total,
    semProcedencia: semProcedencia,
    codigosSemProcedencia: todosCodigos.join(','),
    porTipoCodigo: porTipoCodigo,
    porClasse: porClasse,
    procedencias: listaProcedencias,
    temCodTabFisc0: codTabFiscExistentes.indexOf('0') >= 0,
    temCodTabFisc2: codTabFiscExistentes.indexOf('2') >= 0,
    versaoDisponivelNoCache: temVersaoNoCache,
    amostraMaisRecentes: amostra
}, null, 2);