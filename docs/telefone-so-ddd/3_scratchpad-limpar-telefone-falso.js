var database = require('@nginstack/engine/context/database');
var classes = require('@nginstack/engine/context/classes.js');
var queryUtilities = require('@nginstack/engine/lib/database/QueryUtilities').getInstance();

/*
 * ACAL - limpa o TELEFONE (FONE) e o CELULAR dos clientes com número que não é real. Levantamento de 11/12/2026:
 * 7.916 telefones e 780 celulares, todos vindos do cadastro do Gemco pela integração.
 * Conta só os dígitos e tira os zeros da frente. É "falso" quando:
 *   A. não sobra nenhum dígito (só zeros, ou texto sem número, ex.: "0000000000", "confcelular");
 *   B. todos os dígitos são iguais (9999999999);
 *   C. os 8 últimos dígitos são iguais (8599999999, 85988888888, 8500000000);
 *   D. os 8 últimos alternam dois dígitos diferentes (85323232323);
 *   E. os 8 últimos são sequência (12345678, 87654321, 23456789, 98765432);
 *   F. tem menos de 8 dígitos (não completa um número discável: "8500", "085 22143").
 * Campo com letras E dígitos (texto livre, ex.: "85 FALAR C/ ANA") não é tocado. Mais de 11 dígitos (dois números ou
 * número estrangeiro) também não, salvo +55 do Brasil (o 55 sai e a regra segue). Revisado pelo Douglas em 11/12/2026.
 * O campo fica vazio (NULL). Mesma estrutura da limpeza do DDD (revisada pelo Douglas em 11/12/2026):
 * 1º passo percorre o cache das classes de cliente; 2º passo grava em lotes, conferindo de novo no registro do banco.
 * Rode com APLICAR = false, confira o relatório e só depois troque para true.
 */
var APLICAR = false;
var TAMANHO_LOTE = 1000;
var EXEMPLOS_POR_MOTIVO = 8;
var ALTERADOS_NO_RELATORIO = 100;

var CLASSES_CLIENTE = [
    -1895834525, /* Clientes / Pessoa Fisica */
    -1895834524  /* Clientes / Pessoa Juridica */
];

var SEQUENCIAS = { '12345678': true, '87654321': true, '23456789': true, '98765432': true };

function ehDigito(caractere) {
    return caractere >= '0' && caractere <= '9';
}

function ehLetra(caractere) {
    var minuscula = caractere.toLowerCase();
    return minuscula !== caractere.toUpperCase() || (minuscula >= 'a' && minuscula <= 'z');
}

/* Todos os caracteres do texto iguais ao primeiro. */
function todosIguais(texto) {
    for (var posicao = 1; posicao < texto.length; posicao++) {
        if (texto.charAt(posicao) !== texto.charAt(0)) {
            return false;
        }
    }
    return true;
}

/* Dois dígitos diferentes se alternando (abababab). */
function ehAlternado(texto) {
    if (texto.charAt(0) === texto.charAt(1)) {
        return false;
    }
    for (var posicao = 2; posicao < texto.length; posicao++) {
        if (texto.charAt(posicao) !== texto.charAt(posicao - 2)) {
            return false;
        }
    }
    return true;
}

/**
 * Motivo pelo qual o telefone não é real, ou null quando ele deve ficar como está.
 * Com mais de 11 dígitos (dois números no campo ou número estrangeiro) o campo é preservado,
 * exceto quando começa pelo 55 do Brasil com 12 ou 13 dígitos: o 55 sai e a regra segue.
 * @param {string} texto Valor do campo.
 * @returns {string|null}
 */
function motivoTelefoneFalso(texto) {
    if (!texto) {
        return null;
    }
    var valor = String(texto).trim();
    if (valor === '') {
        return null;
    }
    var digitos = '';
    var temLetra = false;
    for (var posicao = 0; posicao < valor.length; posicao++) {
        var caractere = valor.charAt(posicao);
        if (ehDigito(caractere)) {
            digitos += caractere;
        } else if (ehLetra(caractere)) {
            temLetra = true;
        }
    }
    if (temLetra && digitos !== '') {
        return null; /* texto livre com número: fica para acerto manual */
    }
    var semZeros = digitos;
    while (semZeros.length > 0 && semZeros.charAt(0) === '0') {
        semZeros = semZeros.substr(1);
    }
    if (semZeros === '') {
        return 'A sem número';
    }
    if (todosIguais(semZeros)) {
        return 'B todos os dígitos iguais';
    }
    if (semZeros.length > 11) {
        if (semZeros.length > 13 || semZeros.substr(0, 2) !== '55') {
            return null; /* mais de um número no campo ou número estrangeiro: acerto manual */
        }
        semZeros = semZeros.substr(2);
    }
    if (semZeros.length < 8) {
        return 'F menos de 8 dígitos';
    }
    var oitoUltimosDigitos = semZeros.substr(semZeros.length - 8);
    if (todosIguais(oitoUltimosDigitos)) {
        return 'C número repetido depois do DDD';
    }
    if (ehAlternado(oitoUltimosDigitos)) {
        return 'D número alternado';
    }
    if (SEQUENCIAS[oitoUltimosDigitos]) {
        return 'E sequência';
    }
    return null;
}
var relatorio = {
    aplicar: APLICAR,
    clientesLidosNoCache: 0,
    clientesAAlterar: 0,
    telefonesALimpar: 0,
    celularesALimpar: 0,
    porMotivo: {},
    clientesGravados: 0,
    lotesGravados: 0,
    versoes: [],
    alterados: [],
    exemplos: {}
};

function contaMotivo(campo, motivo, codigo, valor) {
    var chave = campo + ' | ' + motivo;
    if (!relatorio.porMotivo[chave]) {
        relatorio.porMotivo[chave] = 0;
        relatorio.exemplos[chave] = [];
    }
    relatorio.porMotivo[chave]++;
    if (relatorio.exemplos[chave].length < EXEMPLOS_POR_MOTIVO) {
        relatorio.exemplos[chave].push(codigo + ' "' + valor + '"');
    }
}

/* 1º passo: candidatos pelo cache (só leitura; estado do cache restaurado no finally). */
var alvos = {}; /* chave -> { fone: bool, celular: bool } */
var chavesAlvo = [];
for (var indiceClasse = 0; indiceClasse < CLASSES_CLIENTE.length; indiceClasse++) {
    var clientesCache = classes.getCachedDataSet(CLASSES_CLIENTE[indiceClasse]);
    var estadoCache = clientesCache.backupState();
    try {
        for (clientesCache.first(); !clientesCache.eof; clientesCache.next()) {
            relatorio.clientesLidosNoCache++;
            var motivoFone = motivoTelefoneFalso(clientesCache.str('FONE'));
            var motivoCelular = motivoTelefoneFalso(clientesCache.str('CELULAR'));
            if (!motivoFone && !motivoCelular) {
                continue;
            }
            var chaveCliente = clientesCache.num('CHAVE');
            if (alvos[chaveCliente]) {
                continue;
            }
            alvos[chaveCliente] = { fone: motivoFone !== null, celular: motivoCelular !== null };
            chavesAlvo.push(chaveCliente);
            if (motivoFone) {
                relatorio.telefonesALimpar++;
                contaMotivo('fone', motivoFone, clientesCache.str('CODIGO'), clientesCache.str('FONE'));
            }
            if (motivoCelular) {
                relatorio.celularesALimpar++;
                contaMotivo('celular', motivoCelular, clientesCache.str('CODIGO'), clientesCache.str('CELULAR'));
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
                    limparFoneAgora = motivoTelefoneFalso(ds.str('FONE')) !== null;
                }
                if (alvo.celular) {
                    limparCelularAgora = motivoTelefoneFalso(ds.str('CELULAR')) !== null;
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
