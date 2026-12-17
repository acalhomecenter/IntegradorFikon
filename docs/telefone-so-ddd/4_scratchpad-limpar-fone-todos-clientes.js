var database = require('@nginstack/engine/context/database');
var classes = require('@nginstack/engine/context/classes.js');
var queryUtilities = require('@nginstack/engine/lib/database/QueryUtilities').getInstance();

/*
 * ACAL - limpa o campo TELEFONE (FONE) de TODOS os clientes (Pessoa Física e Jurídica). Decisão de 11/12/2026:
 * o telefone fixo vindo do Gemco tem muitos erros; o contato fica no CELULAR, que NÃO é alterado.
 * Levantamento: cerca de 324 mil clientes com FONE preenchido (297 mil "válidos" e 27 mil sem DDD).
 * O valor anterior de cada cliente fica no log de alterações do Engine (ilog, campo FONE nos valores "antes").
 * Revisado pelo Douglas em 11/12/2026.
 * Gemco: rodar junto o sql/63 (a integração deixa de enviar o telefone fixo), senão ele volta na próxima
 * atualização do cliente.
 *
 * 1º passo: percorre o cache das classes de cliente e separa os que têm FONE preenchido.
 * 2º passo: grava em lotes de TAMANHO_LOTE (DataSet próprio por chaves, applyUpdates por lote), no máximo
 * LOTES_POR_EXECUCAO lotes por execução, para o Scratchpad não estourar o tempo. Rode quantas vezes for preciso:
 * a cada execução os já limpos saem da seleção, até "clientesAAlterar: 0".
 * Rode com APLICAR = false, confira o relatório e só depois troque para true (fora do horário de loja).
 */
var APLICAR = false;
var TAMANHO_LOTE = 1000;
var LOTES_POR_EXECUCAO = 5; /* 1ª execução real: 5 (5 mil clientes) para medir o tempo; depois subir para 50 */
var EXEMPLOS = 20;
var ALTERADOS_NO_RELATORIO = 50;

var CLASSES_CLIENTE = [
    -1895834525, /* Clientes / Pessoa Fisica */
    -1895834524  /* Clientes / Pessoa Juridica */
];

function preenchido(texto) {
    if (!texto) {
        return false;
    }
    return String(texto).trim() !== '';
}

var relatorio = {
    aplicar: APLICAR,
    clientesLidosNoCache: 0,
    clientesAAlterar: 0,
    clientesGravadosNestaExecucao: 0,
    jaLimposNoBanco: 0,
    lotesLidos: 0,
    lotesGravados: 0,
    faltamDepoisDestaExecucao: 0,
    versoes: [],
    alterados: [],
    exemplos: []
};

/* 1º passo: candidatos pelo cache (só leitura; estado do cache restaurado no finally).
 * Pessoa Física e Jurídica são classes irmãs: uma chave não aparece nas duas. */
var chavesAlvo = [];
for (var indiceClasse = 0; indiceClasse < CLASSES_CLIENTE.length; indiceClasse++) {
    var clientesCache = classes.getCachedDataSet(CLASSES_CLIENTE[indiceClasse]);
    var estadoCache = clientesCache.backupState();
    try {
        for (clientesCache.first(); !clientesCache.eof; clientesCache.next()) {
            relatorio.clientesLidosNoCache++;
            if (!preenchido(clientesCache.str('FONE'))) {
                continue;
            }
            chavesAlvo.push(clientesCache.num('CHAVE'));
            if (relatorio.exemplos.length < EXEMPLOS) {
                relatorio.exemplos.push(clientesCache.str('CODIGO') + ' - ' + clientesCache.str('NOME') +
                    ' | fone "' + clientesCache.str('FONE') + '" | celular "' + clientesCache.str('CELULAR') + '"');
            }
        }
    } finally {
        clientesCache.restoreState(estadoCache);
    }
}
relatorio.clientesAAlterar = chavesAlvo.length;

/* 2º passo: gravação em lotes (só com APLICAR = true). O limite conta lotes GRAVADOS: se o cache ainda
 * trouxer chaves já limpas na execução anterior, elas são lidas, puladas e a execução segue adiante. */
if (APLICAR) {
    for (var inicio = 0; inicio < chavesAlvo.length; inicio += TAMANHO_LOTE) {
        if (relatorio.lotesGravados >= LOTES_POR_EXECUCAO) {
            break;
        }
        var lote = chavesAlvo.slice(inicio, inicio + TAMANHO_LOTE);
        relatorio.lotesLidos++;
        try {
            var ds = database.query(
                'select * from ENTIDADE ' + queryUtilities.clauseWhereOfKeys('where', 'CHAVE', lote)
            );
            var alteradosNoLote = [];
            for (ds.first(); !ds.eof; ds.next()) {
                if (!preenchido(ds.str('FONE'))) {
                    relatorio.jaLimposNoBanco++; /* já limpo no banco (cache ainda atrasado ou alterado depois) */
                    continue;
                }
                alteradosNoLote.push(ds.num('CHAVE') + ';' + ds.str('FONE'));
                ds.edit();
                ds.setField('FONE', null);
                ds.post();
            }
            if (alteradosNoLote.length > 0) {
                relatorio.versoes.push(database.applyUpdates([ds]));
                relatorio.lotesGravados++;
                relatorio.clientesGravadosNestaExecucao += alteradosNoLote.length;
                var vagas = ALTERADOS_NO_RELATORIO - relatorio.alterados.length;
                if (vagas > 0) {
                    relatorio.alterados = relatorio.alterados.concat(alteradosNoLote.slice(0, vagas));
                }
            }
        } catch (erro) {
            relatorio.erro = 'Falha no lote que começa na posição ' + inicio + ': ' + erro.message +
                '. Os lotes anteriores foram gravados; pode rodar de novo.';
            break;
        }
    }
    relatorio.faltamDepoisDestaExecucao = chavesAlvo.length - relatorio.clientesGravadosNestaExecucao -
        relatorio.jaLimposNoBanco;
} else {
    relatorio.observacao = 'SIMULAÇÃO: nada foi gravado';
    relatorio.faltamDepoisDestaExecucao = chavesAlvo.length;
}

JSON.stringify(relatorio, null, 2);