/*
 * SCRATCHPAD - SOMENTE LEITURA (só database.query e leitura de settings; não grava nada).
 * Revisado pelo Douglas em 27/11/2026.
 * Diagnóstico: por que uma transferência da FIKON não foi integrada no Gemco pelo evento TRANSFERENCIA.
 * Caso: NF-e 29 série 1 da FRANQUIA ARACATI para a Loja 05 Padre Cícero, ChCriação 1938208.
 *
 *   1. a nota em PEDIDO, com cada condição do filtro do MEPedido/monitor avaliada item a item;
 *   2. eventos da nota (autorização SEFAZ), por CRPEDIDO e, na falta, por CHACESSONFE;
 *   3. a nota na fila INTEGRACAO (status, erro, payload válido);
 *   4. a janela do monitor reproduzida com o SQL do próprio MonitorTransferenciaGemco (sem consulta()/grava());
 *   5. marcas de versão do monitor;
 *   6. histórico da fila de transferências;
 *   7. registros sem payload que fazem o monitor abortar;
 *   8. configurações (token só como booleano).
 *
 * Ler o resultado nesta ordem: janelaDoMonitor.erro, janelaDoMonitor.itensQueOMonitorSelecionaria (vazio = nota
 * excluída por filtro), checagens.condicoesQueFalharam, bloqueiosDoMonitor.
 */
/* globals ConstGemcoIntegracao, statusNfe, MonitorTransferenciaGemco, database, classes */
__includeOnce(-1890269120); /* ConstGemcoIntegracao.ijs */
__includeOnce(-1894641964); /* StatusNfe.ijs */
__includeOnce(-1890268278); /* MonitorTransferenciaGemco.ijs */

var settings = require('@nginstack/engine/lib/settings/GeneralSettings').getInstance();
var queryUtilities = require('@nginstack/engine/lib/database/QueryUtilities').getInstance();
var KeysUtilities = require('@nginstack/engine/lib/database/KeysUtilities');
var DBKey = require('@nginstack/engine/lib/dbkey/DBKey');
var StatusNFe = require('ufs:/engine_modules/@innovaro/erp-core/lib/fiscal/StatusNFe.js');

var CH_CRIACAO = 1938208; /* TROCAR para outra transferência, se precisar */

var CLASSE_TRANSF_SAIDAS = -1896646934;    /* Transferências Saídas */
var CLASSE_ESTABELECIMENTOS = -1899933495; /* Estabelecimentos */
var CLASSE_INTEGRACAO_GEMCO = -1890269108; /* mãe das classes lidas pelo IntegradorGemco */
var TIPO_NFE = -1897048033;                /* NF-e */
var CLASSE_EVENTOS_NFE = -1897048099;      /* Eventos de NF-e */
var CLASSE_EVENTO_TRANSF = ConstGemcoIntegracao.Eventos.TRANFERENCIA;
var CLASSE_FILA_TRANSF = ConstGemcoIntegracao.Integracao.EXPORTACAO_EVENTOS_TRANSFERENCIA;
var CLASSE_FILA_EVENTOS = ConstGemcoIntegracao.Integracao.EXPORTACAO_EVENTOS;
var prefixo = ConstGemcoIntegracao.Configuracao.PREFIXO_CONFIGURACAO;
var keysUtilities = new KeysUtilities();

/* getChildrenFromClassesKeys devolve "k1,k2,..." (string) */
function listaDeChaves(texto) {
    return String(texto || '').split(',').map(Number).filter(function (n) { return !!n; });
}

var classesTransf = listaDeChaves(keysUtilities.getChildrenFromClassesKeys(CLASSE_TRANSF_SAIDAS));
var classesEventoNfe = listaDeChaves(keysUtilities.getChildrenFromClassesKeys(CLASSE_EVENTOS_NFE));
var codigosAutorizacao = [statusNfe.AUTORIZADO_USO_NFE.codigo, statusNfe.AUTORIZADO_USO_NFE_FORA_PRAZO.codigo];

function formata(d) {
    return d ? d.toString('yyyy-mm-dd') : null;
}

function campoDaChave(chave, campo) {
    if (!chave) {
        return null;
    }
    try {
        return DBKey.from(chave).str(campo) || null;
    } catch (e) {
        return null;
    }
}

function nome(chave) {
    return campoDaChave(chave, 'iName') || campoDaChave(chave, 'NOME');
}

function classeDaChave(chave) {
    if (!chave) {
        return null;
    }
    try {
        return DBKey.from(chave).num('CLASSE') || null;
    } catch (e) {
        return null;
    }
}

function filhoDe(classe, mae) {
    if (!classe) {
        return false;
    }
    if (classe === mae) {
        return true;
    }
    try {
        return classes.isChildOf(classe, mae);
    } catch (e) {
        return '(erro: ' + e.message + ')';
    }
}

function config(sufixo) {
    try {
        return settings.get(prefixo + sufixo);
    } catch (e) {
        return '(erro: ' + e.message + ')';
    }
}

/* Lê pelo tipo declarado: 'n' número/chave (sem resolver cache), 'd' data, 's' texto. */
function valor(ds, campo, tipo) {
    try {
        if (tipo === 'n') {
            return ds.num(campo);
        }
        if (tipo === 'd') {
            return formata(ds.date(campo));
        }
        return ds.str(campo);
    } catch (e) {
        return '(não lido: ' + e.message + ')';
    }
}

function linhas(ds, campos) {
    var r = [];
    for (ds.first(); !ds.eof; ds.next()) {
        var o = {};
        for (var i = 0; i < campos.length; i++) {
            var partes = campos[i].split(':');
            o[partes[0]] = valor(ds, partes[0], partes[1] || 's');
        }
        r.push(o);
    }
    return r;
}

var resultado = { chCriacao: CH_CRIACAO };

/* 1) A nota em PEDIDO + cada condição do filtro (1 = passa, 0 = exclui) */
var CONDICOES = ['C_STATUSNFE', 'C_MOVIMENTAC', 'C_CHACESSONFE', 'C_DOCFISCAL', 'C_APROVACAO',
    'C_TIPOPEDIDO', 'C_NAOCANCELADO', 'C_EVENTOAUTORIZACAO'];
var pedido = database.query(
    'select p.CHAVE, p.CLASSE, p.TIPO, p.ESTABELECI, p.PESSOA, p.NUMERO, p.EMISSAO, p.MOVIMENTAC, p.VERSAO,' +
    ' p.STATUSNFE, p.CHACESSONFE, p.CHDEVOLUC, p.CHPEDBAIXA, p.BAIXAAUTOM, p.OPERACAOCANCELADA,' +
    ' p.RECURSO, p.QUANTIDADE, p.TOTAL,' +
    ' case when p.STATUSNFE = ' + Number(StatusNFe.ENVIADA) + ' then 1 else 0 end as C_STATUSNFE,' +
    ' case when p.MOVIMENTAC is not null then 1 else 0 end as C_MOVIMENTAC,' +
    ' case when p.CHACESSONFE is not null then 1 else 0 end as C_CHACESSONFE,' +
    ' case when p.PROTOCOLONFE is not null and p.ENVIONFE is not null then 1 else 0 end as C_DOCFISCAL,' +
    ' case when p.APROVACAO is not null and p.CANCELAMENSALDO is null then 1 else 0 end as C_APROVACAO,' +
    ' case when (p.CHPEDBAIXA > 0 and p.BAIXAAUTOM is null and p.MOVIMENTAC is not null)' +
    "  or (p.BAIXAAUTOM = 'S' and p.CHDEVOLUC is null) then 1 else 0 end as C_TIPOPEDIDO," +
    ' case when p.CANCELAMEN is null and p.CHDEVOLUC is null' +
    "  and (p.OPERACAOCANCELADA is null or p.OPERACAOCANCELADA <> 'S') then 1 else 0 end as C_NAOCANCELADO," +
    ' case when exists (select 1 from EVENTO e where e.CRPEDIDO = p.CHCRIACAO' +
    queryUtilities.clauseWhereOfKeys('and', 'e.CLASSE', classesEventoNfe) +
    queryUtilities.clauseWhereOfKeys('and', 'e.STATUSNFE', codigosAutorizacao) +
    ') then 1 else 0 end as C_EVENTOAUTORIZACAO' +
    ' from PEDIDO p ' +
    queryUtilities.clauseWhere('where', 'p.CHCRIACAO', '=', CH_CRIACAO) +
    ' order by p.CHAVE'
);
resultado.pedido = linhas(pedido, ['CHAVE:n', 'CLASSE:n', 'TIPO:n', 'ESTABELECI:n', 'PESSOA:n', 'NUMERO:s',
    'EMISSAO:d', 'MOVIMENTAC:d', 'VERSAO:n', 'STATUSNFE:n', 'CHACESSONFE:s', 'CHDEVOLUC:n', 'CHPEDBAIXA:n',
    'BAIXAAUTOM:s', 'OPERACAOCANCELADA:s', 'RECURSO:n', 'QUANTIDADE:n', 'TOTAL:n'].concat(
    CONDICOES.map(function (c) { return c + ':n'; })));

if (resultado.pedido.length) {
    var p0 = resultado.pedido[0];
    var classe = Number(p0.CLASSE) || null;
    var destino = Number(p0.PESSOA) || null;
    var classeDestino = classeDaChave(destino);
    var falhas = {};
    resultado.pedido.forEach(function (l) {
        CONDICOES.forEach(function (c) {
            if (Number(l[c]) !== 1) {
                falhas[c] = (falhas[c] || 0) + 1;
            }
        });
    });
    resultado.checagens = {
        classeNome: nome(classe),
        classeEhTransferenciaSaida: classesTransf.indexOf(classe) >= 0, /* mesma lista do monitor */
        tipoEhNfe: Number(p0.TIPO) === TIPO_NFE,
        origemNome: nome(Number(p0.ESTABELECI) || null),
        destinoNome: nome(destino),
        classeDestinoNome: nome(classeDestino),
        destinoEhEstabelecimento: filhoDe(classeDestino, CLASSE_ESTABELECIMENTOS),
        origemDiferenteDoDestino: Number(p0.ESTABELECI) !== destino,
        statusNfePedido: p0.STATUSNFE,
        statusNfeEsperado: StatusNFe.ENVIADA,
        maiorVersaoDosItens: resultado.pedido.reduce(function (m, l) { return Math.max(m, Number(l.VERSAO) || 0); }, 0),
        condicoesQueFalharam: falhas /* nº de itens reprovados por condição; {} = todas passam */
    };
}

/* 2) Eventos da nota (o monitor exige classe de NF-e + STATUSNFE 100/150 ligado por CRPEDIDO) */
function ehAutorizacao(e) {
    return classesEventoNfe.indexOf(e.CLASSE) >= 0 &&
        codigosAutorizacao.some(function (c) { return Number(c) === Number(e.STATUSNFE); });
}
function marcaEvento(e) {
    e.classeNome = nome(e.CLASSE);
    e.ehEventoNfe = classesEventoNfe.indexOf(e.CLASSE) >= 0;
    e.ehAutorizacao = ehAutorizacao(e);
    e.ligadoPorCrPedido = e.CRPEDIDO === CH_CRIACAO;
    return e;
}
var camposEvento = ['CHAVE:n', 'CLASSE:n', 'STATUSNFE:n', 'CRPEDIDO:n', 'VERSAO:n', 'DATA:d', 'HORA:s'];
resultado.eventosDaNota = linhas(database.query(
    'select CHAVE, CLASSE, STATUSNFE, CRPEDIDO, VERSAO, DATA, HORA from EVENTO ' +
    queryUtilities.clauseWhere('where', 'CRPEDIDO', '=', CH_CRIACAO) +
    ' order by VERSAO'
), camposEvento).map(marcaEvento);
resultado.codigosAutorizacaoAceitos = codigosAutorizacao;

/* reserva: autorização gravada sem CRPEDIDO (ex.: NF-e emitida fora do NfeServer) */
var chaveAcesso = resultado.pedido.length ? resultado.pedido[0].CHACESSONFE : '';
if (chaveAcesso && !resultado.eventosDaNota.some(function (e) { return e.ehAutorizacao; })) {
    resultado.eventosPelaChaveDeAcesso = linhas(database.query(
        'select CHAVE, CLASSE, STATUSNFE, CRPEDIDO, VERSAO, DATA, HORA from EVENTO ' +
        queryUtilities.clauseWhere('where', 'CHACESSONFE', '=', chaveAcesso) +
        ' order by VERSAO'
    ), camposEvento).map(marcaEvento);
}

/* 3) A nota na fila INTEGRACAO (qualquer classe) */
resultado.filaDaNota = linhas(database.query(
    'select CHAVE, CLASSE, STATUS, MENSAGEMERRO, DATAINCLUSAO, HORAINCLUSAO, DADOSPEDIDO from INTEGRACAO ' +
    queryUtilities.clauseWhere('where', 'CRPEDIDO', '=', CH_CRIACAO)
), ['CHAVE:n', 'CLASSE:n', 'STATUS:n', 'MENSAGEMERRO:s', 'DATAINCLUSAO:d', 'HORAINCLUSAO:s', 'DADOSPEDIDO:s'])
    .map(function (f) {
        var texto = f.DADOSPEDIDO;
        f.classeNome = nome(f.CLASSE);
        f.statusNome = nome(f.STATUS);
        f.payloadVazio = !texto;
        if (texto) {
            try {
                var json = JSON.parse(texto);
                var lista = json instanceof Array ? json : [json];
                f.temEventoTransferencia = lista.some(function (x) { return !!x && x.evento === 'TRANSFERENCIA'; });
            } catch (e) {
                f.payloadJsonInvalido = e.message;
            }
        }
        f.bloqueiaMonitor = (f.CLASSE === CLASSE_FILA_EVENTOS || f.CLASSE === CLASSE_FILA_TRANSF) &&
            (f.payloadVazio || !!f.payloadJsonInvalido);
        f.DADOSPEDIDO = texto ? String(texto).substring(0, 400) : null;
        return f;
    });

/* 4) Janela do monitor: o SQL do próprio MonitorTransferenciaGemco, restrito à nota (só leitura) */
try {
    var monitor = new MonitorTransferenciaGemco();
    var ultimoEvento = monitor._consultaUltimoEventoExportacao();
    var versaoAtual = monitor.internoConsultaVersaoAtual({});
    var sqlMonitor = monitor.internoPreparaSqlPedidos({
        ultimoEvento: ultimoEvento,
        versaoAtual: versaoAtual,
        colunas: ['p.CHAVE', 'p.CHCRIACAO', 'p.VERSAO']
    });
    resultado.janelaDoMonitor = {
        ultimaMarca: ultimoEvento.isEmpty ? null : ultimoEvento.str('OBSERVACAO'),
        versaoAtualIlog: versaoAtual.pedido.num('VERSAO'),
        itensQueOMonitorSelecionaria: linhas(database.query(
            'select x.CHAVE, x.VERSAO from (' + sqlMonitor + ') x ' +
            queryUtilities.clauseWhere('where', 'x.CHCRIACAO', '=', CH_CRIACAO)
        ), ['CHAVE:n', 'VERSAO:n'])
    };
} catch (e) {
    resultado.janelaDoMonitor = { erro: e.message };
}

/* 5) Marcas de versão do monitor (só existem se algo já foi enfileirado) */
var filtroMarcas = queryUtilities.clauseWhere('where', 'CLASSE', '=', CLASSE_EVENTO_TRANSF);
resultado.marcasDoMonitor = {
    total: database.query('select count(*) as QTD from EVENTO ' + filtroMarcas).num('QTD'),
    ultimas: linhas(database.query(
        'select CHAVE, VERSAO, DATA, HORA, OBSERVACAO from EVENTO ' + filtroMarcas +
        ' order by VERSAO desc limit 15'
    ), ['CHAVE:n', 'VERSAO:n', 'DATA:d', 'HORA:s', 'OBSERVACAO:s'])
};

/* 6) Histórico da fila de transferências */
var filtroFila = queryUtilities.clauseWhere('where', 'CLASSE', '=', CLASSE_FILA_TRANSF);
resultado.filaTransferencias = {
    porStatus: linhas(database.query(
        'select STATUS, count(*) as QTD from INTEGRACAO ' + filtroFila + ' group by STATUS'
    ), ['STATUS:n', 'QTD:n']).map(function (f) { f.statusNome = nome(f.STATUS); return f; }),
    ultimas: linhas(database.query(
        'select CHAVE, CRPEDIDO, STATUS, MENSAGEMERRO, DATAINCLUSAO, HORAINCLUSAO from INTEGRACAO ' + filtroFila +
        ' order by DATAINCLUSAO desc, HORAINCLUSAO desc, CHAVE desc limit 15'
    ), ['CHAVE:n', 'CRPEDIDO:n', 'STATUS:n', 'MENSAGEMERRO:s', 'DATAINCLUSAO:d', 'HORAINCLUSAO:s'])
        .map(function (f) { f.statusNome = nome(f.STATUS); return f; })
};

/* 7) Registros sem payload de transferências: fazem preparaPedidosParaExportacao lançar e abortar a execução */
resultado.bloqueiosDoMonitor = linhas(database.query(
    'select i.CHAVE, i.CLASSE, i.CRPEDIDO, i.STATUS, i.MENSAGEMERRO from INTEGRACAO i ' +
    queryUtilities.clauseWhereOfKeys('where', 'i.CLASSE', [CLASSE_FILA_EVENTOS, CLASSE_FILA_TRANSF]) +
    ' and i.DADOSPEDIDO is null' +
    ' and exists (select 1 from PEDIDO p where p.CHCRIACAO = i.CRPEDIDO' +
    queryUtilities.clauseWhereOfKeys('and', 'p.CLASSE', classesTransf) + ')' +
    ' limit 50'
), ['CHAVE:n', 'CLASSE:n', 'CRPEDIDO:n', 'STATUS:n', 'MENSAGEMERRO:s']);

/* 8) Configurações (token só como booleano) */
resultado.configuracao = {
    habilitada: config('.habilitada'),
    dataLimiteConsultaInicial: config('.dataLimiteConsultaInicial'),
    intervaloMinutos: config('.intervaloExecucaoProcessamentoDistribuido'),
    engineServidor: config('.engineServidor'),
    urlBase: config('.urlBase'),
    temToken_token: !!config('.token'),                     /* nome usado na tela de configuração */
    temToken_tokenIntegracao: !!config('.tokenIntegracao'), /* nome lido pelo ExportadorGemcoIntegracao */
    filaTransfEhFilhaDaClasseDoExportador: filhoDe(CLASSE_FILA_TRANSF, CLASSE_INTEGRACAO_GEMCO)
};

JSON.stringify(resultado, null, 2);
