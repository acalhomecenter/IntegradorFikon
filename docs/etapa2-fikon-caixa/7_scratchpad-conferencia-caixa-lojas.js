/*
 * SCRATCHPAD - SOMENTE LEITURA (não grava em INTEGRACAO, EVENTO nem em nenhuma tabela).
 * Monta os payloads que o MonitorCaixaGemco geraria para os estabelecimentos informados (qualquer loja)
 * nos últimos 10 dias, com a mesma consulta e a mesma regra do monitor proposto.
 * Revisado: confere também a versão da ILOG, se MOVDISPO/EVENTO saem na mesma transação e as configurações novas.
 * Não depende dos arquivos novos: pode rodar antes de criá-los.
 */
/* globals ConstGemcoIntegracao */
__includeOnce(-1890269120); /* ConstGemcoIntegracao.ijs */

var queryUtilities = require('@nginstack/engine/lib/database/QueryUtilities').getInstance();
var DBKey = require('@nginstack/engine/lib/dbkey/DBKey');

/*
 * Estabelecimentos a conferir. Vazio = os da grade "Estabelecimentos do caixa" (classe
 * ConstGemcoIntegracao.Classes.ESTABELECIMENTOS_CAIXA). Para conferir uma loja antes de ligá-la,
 * informe a chave do estabelecimento FIKON dela, ex.: [<chave>].
 */
var ESTABELECIMENTOS = [];
var lojasCaixa = [];
var erroConfiguracao = '';
try {
    if (ConstGemcoIntegracao.Classes.ESTABELECIMENTOS_CAIXA) {
        var registrosCaixa = classes.getCachedDataSet(ConstGemcoIntegracao.Classes.ESTABELECIMENTOS_CAIXA);
        for (registrosCaixa.first(); !registrosCaixa.eof; registrosCaixa.next()) {
            lojasCaixa.push({
                estabelecimento: registrosCaixa.num('ESTABELECI'),
                dataCorte: registrosCaixa.date('DATA') ? registrosCaixa.date('DATA').toString('dd/mm/yyyy') : null
            });
        }
    } else {
        erroConfiguracao = ' (ConstGemcoIntegracao.Classes.ESTABELECIMENTOS_CAIXA ainda não preenchida)';
    }
} catch (e) {
    erroConfiguracao = ' (erro ao ler os estabelecimentos do caixa: ' + e.message + ')';
}
if (!ESTABELECIMENTOS.length) {
    ESTABELECIMENTOS = lojasCaixa.map(function (loja) { return loja.estabelecimento; });
}
if (!ESTABELECIMENTOS.length) {
    throw new Error('Informe ESTABELECIMENTOS no topo do scratchpad ou preencha a grade ' +
        '"Estabelecimentos do caixa"' + erroConfiguracao + '.');
}
var DIAS = 10;
/* Preencha com a chave de "Exportação Gemco Caixa" depois de criada, para marcar o que já está na fila. */
var CLASSE_INTEGRACAO_CAIXA = -1890268208; /* Exportação Gemco Lancamentos Caixa */

var OPERACAO_ORIGEM_TRANSFERENCIA = -1897050898;
var TIPOS_DINHEIRO = [-1897048580 /* DH MovDispo */, -1899931623 /* DH Título */];
var SANGRIA = -1896047573;
var SANGRIA_FINALIZACAO = -1896045259;
var SUPRIMENTO_INICIALIZACAO = -1896045258;
var CLASSES_EVENTO = [SANGRIA, SANGRIA_FINALIZACAO, SUPRIMENTO_INICIALIZACAO];
var PREFIXO_CONFERENCIA_CEGA = 'Edição de Conferência Cega (';

var dataInicial = new Date(dbCache.dbDate.getTime());
dataInicial.setHours(0, 0, 0, 0);
dataInicial.setDate(dataInicial.getDate() - DIAS);
var filtroData = ' and m.EMISSAO >= ' + dataInicial.toSqlString('MM/DD/YYYY');

function nome(chave) {
    return chave ? DBKey.from(chave).str('NOME') : null;
}

/* Lê um campo pelo cache sem interromper o script se a tabela não tiver cache. */
function campo(chave, nomeCampo) {
    try {
        return chave ? DBKey.from(chave).str(nomeCampo) : null;
    } catch (e) {
        return '(sem cache: ' + e.message + ')';
    }
}

/* 1) Diagnóstico: todas as linhas de caixa de transferência da loja no período, por TIPO e classe de evento.
      Serve para conferir qual chave de DH aparece na MOVDISPO.TIPO e quais classes existem. */
var diag = database.query(
    'select m.TIPO, e.CLASSE, count(*) as QTD from MOVDISPO m' +
    ' left join EVENTO e on e.CHCRIACAO = m.CHCRIACAO' +
    ' where m.OPERACAOORIGEM = ' + OPERACAO_ORIGEM_TRANSFERENCIA +
    ' and m.DISPONIVEL = m.CAIXA' +
    queryUtilities.clauseWhereOfKeys('and', 'm.ESTABELECI', ESTABELECIMENTOS) +
    filtroData +
    ' group by m.TIPO, e.CLASSE'
);
var diagnostico = [];
for (diag.first(); !diag.eof; diag.next()) {
    diagnostico.push({
        tipo: diag.num('TIPO'),
        tipoCodigo: campo(diag.num('TIPO'), 'CODIGO'),
        classeEvento: diag.num('CLASSE') || null,
        classeEventoNome: campo(diag.num('CLASSE'), 'iName'),
        quantidade: diag.num('QTD')
    });
}

/* 2) Mesma consulta do monitor (sem o filtro de histórico, para mostrar o que ele descartaria). */
var movs = database.query(
    'select m.CHAVE, m.CHCRIACAO, m.EMISSAO, m.EMISSAOH, m.VALOR, m.TIPO, m.CAIXA, m.DISPONIVEL,' +
    ' m.ESTABELECI, m.HISTORICO, m.PESSOA, m.CHCONFERENCIACEGA, m.VERSAO, m.NUMERO,' +
    ' e.CHAVE as CHAVEEVENTO, e.CLASSE as CLASSEEVENTO, e.AGENTE as AGENTEEVENTO,' +
    ' e.USUARIO as USUARIOEVENTO, e.VERSAO as VERSAOEVENTO' +
    ' from MOVDISPO m inner join EVENTO e on e.CHCRIACAO = m.CHCRIACAO' +
    ' where m.OPERACAOORIGEM = ' + OPERACAO_ORIGEM_TRANSFERENCIA +
    ' and m.DISPONIVEL = m.CAIXA and m.TITULOBXPARCIAL is null and m.PESSOACONTRATO is null' +
    queryUtilities.clauseWhereOfKeys('and', 'm.TIPO', TIPOS_DINHEIRO) +
    queryUtilities.clauseWhereOfKeys('and', 'e.CLASSE', CLASSES_EVENTO) +
    queryUtilities.clauseWhereOfKeys('and', 'm.ESTABELECI', ESTABELECIMENTOS) +
    filtroData
);
movs.indexFieldNames = 'CHCRIACAO;CHAVEEVENTO';

/* 1b) Versões (somente leitura): a ILOG precisa ter versão para a MOVDISPO e ela deve ser >= a maior
       VERSAO das linhas das lojas; se vier nula, o monitor só consegue trabalhar pela data de corte. */
var versaoIlog = database.query(
    'select MAX(IVERSION) as VERSAO from ILOG where ITABLECLASS = -2008888000 /* Movimentação de Disponíveis */'
);
var versaoLoja = database.query(
    'select MAX(m.VERSAO) as VERSAO from MOVDISPO m where m.OPERACAOORIGEM = ' + OPERACAO_ORIGEM_TRANSFERENCIA +
    queryUtilities.clauseWhereOfKeys('and', 'm.ESTABELECI', ESTABELECIMENTOS) + filtroData
);

/* 1c) Estabelecimentos do caixa cadastrados (somente leitura), com a data de corte de cada um. */
var configuracoes = {
    classeEstabelecimentosCaixa: ConstGemcoIntegracao.Classes.ESTABELECIMENTOS_CAIXA,
    estabelecimentosCaixa: lojasCaixa,
    aviso: erroConfiguracao || null
};

/* Marca o que já está na fila (somente leitura). */
var naFila = {};
if (CLASSE_INTEGRACAO_CAIXA && !movs.isEmpty) {
    var chaves = [];
    for (movs.first(); !movs.eof; movs.next()) {
        chaves.push(movs.num('CHCRIACAO'));
    }
    var integ = database.query(
        'select CRPEDIDO, STATUS from INTEGRACAO ' +
        queryUtilities.clauseWhereOfKeys('where', 'CLASSE', [CLASSE_INTEGRACAO_CAIXA]) +
        queryUtilities.clauseWhereOfKeys('and', 'CRPEDIDO', chaves)
    );
    for (integ.first(); !integ.eof; integ.next()) {
        naFila[integ.num('CRPEDIDO')] = integ.num('STATUS');
    }
}

var payloads = [];
var descartados = [];
var vistos = {};

for (movs.first(); !movs.eof; movs.next()) {
    var ch = movs.num('CHCRIACAO');
    if (vistos[ch]) {
        continue;
    }
    vistos[ch] = true;

    var historico = movs.str('HISTORICO');
    if (historico && historico.indexOf(PREFIXO_CONFERENCIA_CEGA) === 0) {
        descartados.push({ chCriacao: ch, motivo: 'Acerto de conferência cega', historico: historico, valor: movs.num('VALOR') });
        continue;
    }

    /* Agrupa as linhas da mesma operação (mesma regra do monitor). */
    var state = movs.backupState();
    var chaveMov = movs.num('CHAVE');
    var ehSangria = false, ehFundo = false, fechamento = false, erro = null, classesOperacao = [];
    try {
        while (!movs.eof && movs.num('CHCRIACAO') === ch) {
            if (movs.num('CHAVE') !== chaveMov) {
                erro = 'Mais de uma linha de caixa para a mesma operação';
            }
            var cl = movs.num('CLASSEEVENTO');
            classesOperacao.push(cl);
            if (cl === SUPRIMENTO_INICIALIZACAO) {
                ehFundo = true;
            } else {
                ehSangria = true;
                if (cl === SANGRIA_FINALIZACAO) {
                    fechamento = true;
                }
            }
            movs.next();
        }
    } finally {
        movs.restoreState(state);
    }

    var valor = movs.num('VALOR');
    if (!erro && ehSangria && ehFundo) {
        erro = 'Eventos de sangria e suprimento na mesma operação';
    }
    if (!erro && (!valor || (ehSangria && valor > 0) || (ehFundo && valor < 0))) {
        erro = 'Valor incompatível: ' + valor;
    }

    var emissao = movs.date('EMISSAO');
    var hora = movs.str('EMISSAOH') || '00:00:00';
    if (hora.length === 5) {
        hora += ':00';
    }

    var payload = {
        evento: ehFundo ? 'CAIXA_FUNDO_TROCO' : 'CAIXA_SANGRIA',
        chCriacao: ch,
        estabelecimento: movs.num('ESTABELECI'),
        caixaFikon: movs.num('CAIXA'),
        codigoCaixaFikon: DBKey.from(movs.num('CAIXA')).str('CODIGO'),
        valorCaixa: Math.round(Math.abs(valor) * 100) / 100,
        formaPagamento: 'DH',
        dataHoraOperacao: emissao ? emissao.toString('yyyy-mm-dd') + 'T' + hora : null,
        operador: nome(movs.num('PESSOA') || movs.num('USUARIOEVENTO')),
        autorizador: nome(movs.num('AGENTEEVENTO')),
        historico: historico,
        fechamento: fechamento,
        numero: String(ch),
        dataProcessamentoWebook: dbCache.dbDate.toISOString()
    };

    payloads.push({
        /* Campos de conferência (não vão no payload real). */
        conferencia: {
            erroQueGerariaFalha: erro,
            jaNaFila: ch in naFila ? naFila[ch] : false,
            tipoMovDispo: movs.num('TIPO'),
            classesEvento: classesOperacao,
            versaoMovDispo: movs.num('VERSAO'),
            versaoEvento: movs.num('VERSAOEVENTO'),
            /* false indica MOVDISPO e EVENTO gravados em transações diferentes (risco de o join perder a linha). */
            mesmaTransacao: movs.num('VERSAO') === movs.num('VERSAOEVENTO'),
            numeroMovDispo: movs.str('NUMERO'),
            pessoaMovDispo: nome(movs.num('PESSOA')),
            usuarioEvento: nome(movs.num('USUARIOEVENTO')),
            agenteEvento: nome(movs.num('AGENTEEVENTO')),
            chConferenciaCega: movs.num('CHCONFERENCIACEGA') || null
        },
        /* O que iria em INTEGRACAO.DADOSPEDIDO. */
        dadospedido: JSON.stringify([payload])
    });
}

JSON.stringify({
    periodoDesde: dataInicial.toString('dd/mm/yyyy'),
    estabelecimentos: ESTABELECIMENTOS,
    versaoIlogMovDispo: versaoIlog.num('VERSAO') || null,
    maiorVersaoMovDispoDasLojas: versaoLoja.num('VERSAO') || null,
    configuracoes: configuracoes,
    diagnosticoTipoClasse: diagnostico,
    totalPayloads: payloads.length,
    payloads: payloads,
    descartados: descartados
}, null, 2);
