/*
 * SCRATCHPAD - SOMENTE LEITURA (não grava em nenhuma tabela). Versão revisada.
 * Confere, em qualquer loja que já use a conferência cega, como a divergência fica gravada na MOVDISPO,
 * para validar os filtros do MonitorCaixaGemco (sobra/falta):
 *   - DISPONIVEL = CAIXA, TIPO de dinheiro, TITULOBXPARCIAL / PESSOACONTRATO nulos;
 *   - OPERACAOORIGEM (o monitor revisado exige Transferência também na divergência);
 *   - classes de EVENTO no mesmo CHCRIACAO (Supermercado/Fortes PDV: Sangria = falta, Suprimento = sobra);
 *   - sinal do valor na linha do caixa (positivo = sobra, negativo = falta).
 * SQL sem GROUP BY posicional e sem LIMIT, para rodar em qualquer banco.
 */
var DBKey = require('@nginstack/engine/lib/dbkey/DBKey');
var queryUtilities = require('@nginstack/engine/lib/database/QueryUtilities').getInstance();

var DIAS = 60;
var MAX_EXEMPLOS = 20;
var PREFIXO_DIVERGENCIA = 'Divergência de Conferência Cega (';
var PREFIXO_EDICAO = 'Edição de Conferência Cega (';
var OPERACAO_ORIGEM_TRANSFERENCIA = -1897050898;
var TIPOS_DINHEIRO = [-1897048580 /* DH MovDispo */, -1899931623 /* DH Título */];
var CLASSES_EVENTO_MONITOR = [-1896047573 /* Sangria */, -1896045259 /* Sangria/Finalização */,
    -1896045258 /* Suprimento/Inicialização */];

var dataInicial = new Date(dbCache.dbDate.getTime());
dataInicial.setHours(0, 0, 0, 0);
dataInicial.setDate(dataInicial.getDate() - DIAS);
var filtroData = ' and m.EMISSAO >= ' + dataInicial.toSqlString('MM/DD/YYYY');

function campo(chave, nomeCampo) {
    try {
        return chave ? DBKey.from(chave).str(nomeCampo) : null;
    } catch (e) {
        return '(sem cache)';
    }
}

/* 1) Resumo por estabelecimento, operação origem, tipo, linha do caixa, nulidades e sinal. */
var exprLinhaCaixa = 'case when m.DISPONIVEL = m.CAIXA then 1 else 0 end';
var exprNulos = 'case when m.TITULOBXPARCIAL is null and m.PESSOACONTRATO is null then 1 else 0 end';
var exprSinal = 'case when m.VALOR > 0 then 1 else -1 end';
var resumo = database.query(
    'select m.ESTABELECI, m.OPERACAOORIGEM, m.TIPO, ' + exprLinhaCaixa + ' as LINHACAIXA, ' +
    exprNulos + ' as NULOSOK, ' + exprSinal + ' as SINAL, count(*) as QTD, sum(m.VALOR) as TOTAL' +
    ' from MOVDISPO m' +
    " where m.HISTORICO like '" + PREFIXO_DIVERGENCIA + "%'" + filtroData +
    ' group by m.ESTABELECI, m.OPERACAOORIGEM, m.TIPO, ' + exprLinhaCaixa + ', ' + exprNulos + ', ' + exprSinal
);
var linhasResumo = [];
for (resumo.first(); !resumo.eof; resumo.next()) {
    linhasResumo.push({
        estabelecimento: resumo.num('ESTABELECI'),
        estabelecimentoNome: campo(resumo.num('ESTABELECI'), 'NOME'),
        operacaoOrigem: resumo.num('OPERACAOORIGEM'),
        operacaoOrigemNome: campo(resumo.num('OPERACAOORIGEM'), 'iName'),
        operacaoOrigemEhTransferencia: resumo.num('OPERACAOORIGEM') === OPERACAO_ORIGEM_TRANSFERENCIA,
        tipo: resumo.num('TIPO'),
        tipoDinheiroAceito: TIPOS_DINHEIRO.indexOf(resumo.num('TIPO')) >= 0,
        linhaDoCaixa: resumo.num('LINHACAIXA') === 1,
        titulobxparcialPessoacontratoNulos: resumo.num('NULOSOK') === 1,
        sinal: resumo.num('SINAL') > 0 ? 'positivo' : 'negativo',
        quantidade: resumo.num('QTD'),
        total: resumo.num('TOTAL')
    });
}

/* 2) Classes de EVENTO no mesmo CHCRIACAO das divergências (todas as classes, não só as do monitor). */
var eventos = database.query(
    'select e.CLASSE, count(distinct m.CHCRIACAO) as QTD from MOVDISPO m' +
    ' inner join EVENTO e on e.CHCRIACAO = m.CHCRIACAO' +
    " where m.HISTORICO like '" + PREFIXO_DIVERGENCIA + "%'" +
    ' and m.DISPONIVEL = m.CAIXA' + filtroData +
    ' group by e.CLASSE'
);
var classes = [];
for (eventos.first(); !eventos.eof; eventos.next()) {
    classes.push({
        classe: eventos.num('CLASSE'),
        nome: campo(eventos.num('CLASSE'), 'iName'),
        casaNoLeftJoinDoMonitor: CLASSES_EVENTO_MONITOR.indexOf(eventos.num('CLASSE')) >= 0,
        operacoes: eventos.num('QTD')
    });
}

/* 3) Linhas de caixa mais recentes, com o que o monitor revisado enviaria. */
var ultimas = database.query(
    'select m.CHAVE, m.CHCRIACAO, m.ESTABELECI, m.CAIXA, m.EMISSAO, m.EMISSAOH, m.VALOR, m.HISTORICO,' +
    ' m.PESSOA, m.VERSAO, m.OPERACAOORIGEM, m.TIPO, e.CLASSE as CLASSEEVENTO' +
    ' from MOVDISPO m' +
    ' left join EVENTO e on e.CHCRIACAO = m.CHCRIACAO' +
    queryUtilities.clauseWhereOfKeys('and', 'e.CLASSE', CLASSES_EVENTO_MONITOR) +
    " where m.HISTORICO like '" + PREFIXO_DIVERGENCIA + "%'" +
    ' and m.DISPONIVEL = m.CAIXA' + filtroData +
    ' order by m.VERSAO desc'
);
var exemplos = [];
for (ultimas.first(); !ultimas.eof && exemplos.length < MAX_EXEMPLOS; ultimas.next()) {
    var entraNoMonitor = ultimas.num('OPERACAOORIGEM') === OPERACAO_ORIGEM_TRANSFERENCIA &&
        TIPOS_DINHEIRO.indexOf(ultimas.num('TIPO')) >= 0;
    exemplos.push({
        chCriacao: ultimas.num('CHCRIACAO'),
        estabelecimento: ultimas.num('ESTABELECI'),
        caixa: campo(ultimas.num('CAIXA'), 'CODIGO'),
        emissao: ultimas.date('EMISSAO') ? ultimas.date('EMISSAO').toString('dd/mm/yyyy') : null,
        hora: ultimas.str('EMISSAOH'),
        valor: ultimas.num('VALOR'),
        classeEventoNoLeftJoin: campo(ultimas.num('CLASSEEVENTO'), 'iName'),
        entraNoMonitorRevisado: entraNoMonitor,
        eventoQueSeriaEnviado: entraNoMonitor ? (ultimas.num('VALOR') > 0 ? 'CAIXA_SOBRA' : 'CAIXA_FALTA') : null,
        historico: ultimas.str('HISTORICO'),
        pessoa: campo(ultimas.num('PESSOA'), 'NOME')
    });
}

/* 4) Acertos da edição da conferência cega (ficam fora do monitor): quantidade e total no período. */
var edicoes = database.query(
    'select count(*) as QTD, sum(m.VALOR) as TOTAL from MOVDISPO m' +
    " where m.HISTORICO like '" + PREFIXO_EDICAO + "%'" +
    ' and m.DISPONIVEL = m.CAIXA' + filtroData
);

JSON.stringify({
    periodoDesde: dataInicial.toString('dd/mm/yyyy'),
    resumo: linhasResumo,
    classesEventoNoMesmoChCriacao: classes,
    exemplos: exemplos,
    acertosEdicaoConferenciaCegaForaDoMonitor: { quantidade: edicoes.num('QTD'), total: edicoes.num('TOTAL') }
}, null, 2);