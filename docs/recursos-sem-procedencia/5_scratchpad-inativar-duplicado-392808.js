var database = require('@nginstack/engine/context/database');
var classes = require('@nginstack/engine/context/classes');

/*
 * ACAL - inativa o recurso DUPLICADO do código 392808 (chave 300997), no mesmo padrão dos
 * duplicados tratados em 25/11/2026 (458696-DUP, 546638-DUP, 668187-DUP): código com sufixo -DUP,
 * INATIVO, FORADELINHA e SUSPENSAO com a data de hoje, e procedência Nacional se estiver vazia.
 * O registro bom (296758) não é tocado. Rode com APLICAR = false, confira e só depois troque para true.
 * Leituras pelo cache (somente leitura, estado restaurado); gravação num DataSet próprio, carregado do banco.
 * Revisado pelo Douglas em 10/12/2026.
 */
var APLICAR = false;
var CHAVE_DUPLICADO = 300997;
var CHAVE_BOM = 296758;
var CHAVE_PROCEDENCIA_NACIONAL = -1899999574; /* CODTABFISC '0' na ACAL */
var CODIGO = '392808';
var NOVO_CODIGO = CODIGO + '-DUP';

var relatorio = {
    aplicar: APLICAR, gravado: false, problemas: [], referencias: {}, chavesComCodigo: [],
    procedenciaNacional: null, antes: null, depoisNoDataSet: null, versao: null
};

/*
 * Referências ao duplicado em todas as tabelas com coluna RECURSO (26, levantadas em 10/12/2026).
 * Por SQL porque a verificação é na tabela inteira (todas as classes), inclusive TABELA, que não tem
 * equivalente num cache por classe. CODIGO é conferido pelo cache mais abaixo.
 */
var TABELAS_REFERENCIA = ['contabil', 'estoqueintegracao', 'estoquepaf', 'etapa', 'etaparec', 'evento', 'fator',
    'idatarel', 'impprecoforn', 'inventar', 'listaproditem', 'movdepos', 'movdispo', 'movimentacao', 'movimentoecf',
    'movponto', 'pedido', 'promocao', 'requisic', 'solicitacao', 'tabela', 'tarefa', 'valmoind', 'vincula',
    'vinculamovimentac', 'xpackinglist'];
TABELAS_REFERENCIA.forEach(function (tabela) {
    var dsReferencia = database.query('select count(*) as QTD from ' + tabela + ' where RECURSO = ' + CHAVE_DUPLICADO);
    var quantidade = dsReferencia.num('QTD');
    relatorio.referencias[tabela] = quantidade;
    if (quantidade > 0) {
        relatorio.problemas.push('Duplicado tem ' + quantidade + ' registro(s) em ' + tabela + '.');
    }
});

/* Recursos: só 296758 e 300997 com o código, novo código livre, registro bom ativo. */
var recursos = classes.getCachedDataSet(-1897050565 /* Materiais e Produtos */);
var estadoRecursos = recursos.backupState();
try {
    recursos.indexFieldNames = 'CODIGO';
    if (recursos.find(CODIGO)) {
        while (!recursos.eof && recursos.str('CODIGO') === CODIGO) {
            relatorio.chavesComCodigo.push(recursos.num('CHAVE'));
            recursos.next();
        }
    }
    if (relatorio.chavesComCodigo.length !== 2 || relatorio.chavesComCodigo.indexOf(CHAVE_BOM) < 0 ||
            relatorio.chavesComCodigo.indexOf(CHAVE_DUPLICADO) < 0) {
        relatorio.problemas.push('O código ' + CODIGO + ' deveria estar só em ' + CHAVE_BOM + ' e ' + CHAVE_DUPLICADO +
            '; está em: ' + relatorio.chavesComCodigo.join(', ') + '.');
    }
    if (recursos.find(NOVO_CODIGO)) {
        relatorio.problemas.push('Já existe recurso com o código ' + NOVO_CODIGO + '.');
    }
    if (!recursos.findKey(CHAVE_BOM)) {
        relatorio.problemas.push('Registro bom ' + CHAVE_BOM + ' não encontrado no cache.');
    } else if (recursos.str('CODIGO') !== CODIGO || recursos.val('INATIVO')) {
        relatorio.problemas.push('O registro bom ' + CHAVE_BOM + ' não está ativo com o código ' + CODIGO + '.');
    }
} finally {
    recursos.restoreState(estadoRecursos);
}

/* Códigos adicionais: nenhum filho do duplicado e novo código livre também em CODIGO. */
var codigosRecurso = classes.getCachedDataSet(-1897047986 /* Códigos de Recurso */);
var estadoCodigos = codigosRecurso.backupState();
try {
    codigosRecurso.indexFieldNames = 'MAE';
    if (codigosRecurso.find(CHAVE_DUPLICADO)) {
        relatorio.problemas.push('Duplicado tem código(s) adicional(is) em CODIGO.');
    }
    codigosRecurso.indexFieldNames = 'CODIGO';
    if (codigosRecurso.find(NOVO_CODIGO)) {
        relatorio.problemas.push('O código ' + NOVO_CODIGO + ' já existe em Códigos de Recurso.');
    }
} finally {
    codigosRecurso.restoreState(estadoCodigos);
}

/* Procedência Nacional: confere a chave esperada e o código fiscal. */
var procedencias = classes.getCachedDataSet(-2007677000 /* Códigos de Procedência */);
var estadoProcedencias = procedencias.backupState();
try {
    if (procedencias.findKey(CHAVE_PROCEDENCIA_NACIONAL) && procedencias.str('CODTABFISC') === '0') {
        relatorio.procedenciaNacional = CHAVE_PROCEDENCIA_NACIONAL;
    }
} finally {
    procedencias.restoreState(estadoProcedencias);
}
if (!relatorio.procedenciaNacional) {
    relatorio.problemas.push('Procedência ' + CHAVE_PROCEDENCIA_NACIONAL + " não encontrada com código fiscal '0'.");
}

/* DataSet próprio, carregado do banco só com o duplicado (não toca no cache). */
var ds = database.query('select * from RECURSO where CHAVE = ' + CHAVE_DUPLICADO);
if (ds.isEmpty) {
    relatorio.problemas.push('Recurso ' + CHAVE_DUPLICADO + ' não encontrado.');
} else {
    relatorio.antes = {
        codigo: ds.str('CODIGO'), inativo: ds.str('INATIVO'), foraDeLinha: ds.str('FORADELINHA'),
        suspensao: ds.str('SUSPENSAO'), procedencia: ds.num('PROCEDENCI')
    };
    if (ds.str('CODIGO') !== CODIGO) {
        relatorio.problemas.push('O recurso ' + CHAVE_DUPLICADO + ' está com o código ' + ds.str('CODIGO') +
            ', não ' + CODIGO + '.');
    }
}

if (!relatorio.problemas.length) {
    var hoje = new Date();
    hoje.setHours(0, 0, 0, 0);
    ds.edit();
    ds.setField('CODIGO', NOVO_CODIGO);
    ds.setField('INATIVO', hoje);
    ds.setField('FORADELINHA', hoje);
    ds.setField('SUSPENSAO', hoje);
    if (!ds.num('PROCEDENCI')) {
        ds.setField('PROCEDENCI', relatorio.procedenciaNacional);
    }
    ds.post();
    relatorio.depoisNoDataSet = {
        codigo: ds.str('CODIGO'), inativo: ds.str('INATIVO'), foraDeLinha: ds.str('FORADELINHA'),
        suspensao: ds.str('SUSPENSAO'), procedencia: ds.num('PROCEDENCI')
    };
    if (APLICAR) {
        relatorio.versao = database.applyUpdates([ds]);
        relatorio.gravado = true;
    }
}

JSON.stringify(relatorio, null, 2);
