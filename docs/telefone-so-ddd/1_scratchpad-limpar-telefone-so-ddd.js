var database = require('@nginstack/engine/context/database');
var classes = require('@nginstack/engine/context/classes.js');
var queryUtilities = require('@nginstack/engine/lib/database/QueryUtilities').getInstance();

/*
 * ACAL - limpa o TELEFONE (FONE) e o CELULAR dos clientes que estão só com o DDD (de 1 a 3 dígitos, ex.: "85",
 * "085", "(85)"). Levantamento de 11/12/2026: 18.802 telefones e 1.704 celulares, todos vindos da integração de
 * clientes do Gemco (SP_FIKON_INSERT_CLIENTE juntava o DDD com um número vazio).
 * O campo fica vazio (NULL). Telefone com número de verdade, ou com texto (letras), não é tocado.
 * 1º passo: percorre o cache de ENTIDADE (cachedData = true) das classes de cliente e separa os que são só DDD.
 * 2º passo: grava em lotes de TAMANHO_LOTE clientes; cada lote é um DataSet próprio carregado pelas chaves e
 * gravado numa transação (applyUpdates). Pode rodar de novo: o que já foi limpo não entra mais.
 * Rode com APLICAR = false, confira o relatório e só depois troque para true (de preferência fora do horário de loja).
 * Revisado pelo Douglas em 11/12/2026.
 */
var APLICAR = false;
var TAMANHO_LOTE = 1000;
var EXEMPLOS = 30;
var ALTERADOS_NO_RELATORIO = 100; /* o total sempre aparece; a lista vai até este limite */

var CLASSES_CLIENTE = [
    -1895834525, /* Clientes / Pessoa Fisica */
    -1895834524  /* Clientes / Pessoa Juridica */
];

/* Caractere aceito num campo que só tem DDD: dígito ou separador. */
function caractereDeDdd(caractere) {
    if (caractere >= '0' && caractere <= '9') {
        return true;
    }
    return caractere === '(' || caractere === ')' || caractere === ' ' || caractere === '-' || caractere === '.';
}

/* Quantos dígitos o texto tem (sem RegExp: o Scratchpad não tem o global RegExp). */
function quantidadeDeDigitos(valor) {
    var total = 0;
    for (var posicao = 0; posicao < valor.length; posicao++) {
        var caractere = valor.charAt(posicao);
        if (caractere >= '0' && caractere <= '9') {
            total++;
        }
    }
    return total;
}

/* Só DDD: de 1 a 3 dígitos e nenhuma letra (não mexe em texto livre como "85 FALAR C/ ANA"). */
function soDdd(texto) {
    if (!texto) {
        return false;
    }
    var valor = String(texto).trim();
    var digitos = quantidadeDeDigitos(valor);
    if (digitos < 1 || digitos > 3) {
        return false;
    }
    for (var posicao = 0; posicao < valor.length; posicao++) {
        if (!caractereDeDdd(valor.charAt(posicao))) {
            return false;
        }
    }
    return true;
}

var relatorio = {
    aplicar: APLICAR,
    clientesLidosNoCache: 0,
    clientesAAlterar: 0,
    telefonesALimpar: 0,
    celularesALimpar: 0,
    clientesGravados: 0,
    lotesGravados: 0,
    versoes: [],
    alterados: [],
    exemplos: []
};

/* 1º passo: candidatos pelo cache (só leitura; estado do cache restaurado no finally). */
var alvos = {}; /* chave -> { fone: bool, celular: bool } */
var chavesAlvo = [];
for (var indiceClasse = 0; indiceClasse < CLASSES_CLIENTE.length; indiceClasse++) {
    var clientesCache = classes.getCachedDataSet(CLASSES_CLIENTE[indiceClasse]);
    var estadoCache = clientesCache.backupState();
    try {
        for (clientesCache.first(); !clientesCache.eof; clientesCache.next()) {
            relatorio.clientesLidosNoCache++;
            var limparFone = soDdd(clientesCache.str('FONE'));
            var limparCelular = soDdd(clientesCache.str('CELULAR'));
            if (!limparFone && !limparCelular) {
                continue;
            }
            var chaveCliente = clientesCache.num('CHAVE');
            if (alvos[chaveCliente]) {
                continue;
            }
            alvos[chaveCliente] = { fone: limparFone, celular: limparCelular };
            chavesAlvo.push(chaveCliente);
            if (limparFone) {
                relatorio.telefonesALimpar++;
            }
            if (limparCelular) {
                relatorio.celularesALimpar++;
            }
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

/* 2º passo: gravação em lotes (só com APLICAR = true). */
if (APLICAR) {
    for (var inicio = 0; inicio < chavesAlvo.length; inicio += TAMANHO_LOTE) {
        var lote = chavesAlvo.slice(inicio, inicio + TAMANHO_LOTE);
        try {
            var ds = database.query(
                'select * from ENTIDADE ' + queryUtilities.clauseWhereOfKeys('where', 'CHAVE', lote)
            );
            var alteradosNoLote = [];
            for (ds.first(); !ds.eof; ds.next()) {
                var alvo = alvos[ds.num('CHAVE')];
                /* confere de novo no registro do banco: pode ter mudado depois da leitura do cache */
                var limparFoneAgora = false;
                var limparCelularAgora = false;
                if (alvo.fone) {
                    limparFoneAgora = soDdd(ds.str('FONE'));
                }
                if (alvo.celular) {
                    limparCelularAgora = soDdd(ds.str('CELULAR'));
                }
                if (!limparFoneAgora && !limparCelularAgora) {
                    continue;
                }
                alteradosNoLote.push(ds.num('CHAVE') + ';' + ds.str('FONE') + ';' + ds.str('CELULAR'));
                ds.edit();
                if (limparFoneAgora) {
                    ds.setField('FONE', null);
                }
                if (limparCelularAgora) {
                    ds.setField('CELULAR', null);
                }
                ds.post();
            }
            if (alteradosNoLote.length > 0) {
                relatorio.versoes.push(database.applyUpdates([ds]));
                relatorio.lotesGravados++;
                relatorio.clientesGravados += alteradosNoLote.length;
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
} else {
    relatorio.observacao = 'SIMULAÇÃO: nada foi gravado';
}

JSON.stringify(relatorio, null, 2);
