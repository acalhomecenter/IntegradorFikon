/* globals MonitorExportacao, ConstGemcoIntegracao, database, dbCache, classes */

__includeOnce(-1896954264); /* MonitorExportacao.ijs */
__includeOnce(-1890269120); /* ConstGemcoIntegracao.ijs */

var inherits = require('@nginstack/engine/lib/object/inherits');
var queryUtilities = require('@nginstack/engine/lib/database/QueryUtilities').getInstance();
var DBKey = require('@nginstack/engine/lib/dbkey/DBKey');
var KeysUtilities = require('@nginstack/engine/lib/database/KeysUtilities');
var keysUtilities = new KeysUtilities();

/**
 * Monitora as sangrias, os fundos de troco (suprimento de inicialização de período) e as
 * sobras/faltas (divergência da conferência cega) feitos em dinheiro nos caixas da Frente de
 * Loja e enfileira um registro na tabela INTEGRACAO para cada operação, no envelope já usado
 * pelo ExportadorGemcoIntegracao.
 *
 * Fonte: MOVDISPO (linha do caixa, DISPONIVEL = CAIXA, OPERACAOORIGEM Transferência).
 * Sangria e fundo de troco: ligada ao EVENTO do Store pelo CHCRIACAO. Sobra/falta: histórico
 * "Divergência de Conferência Cega (...)" (todos os caminhos do Store gravam pelo
 * StoreTransferenciaDisponivel.transferenciaLoja). O recorte é feito pela VERSAO da MOVDISPO,
 * porque a gravação no PDV é assíncrona (tarefa GravarSangriaSuprimento). Uma janela de
 * revisão por data de emissão cobre registros que ficaram abaixo da versão já lida
 * (commit concorrente); a fila é deduplicada por CHCRIACAO, então reler não duplica.
 *
 * Herda direto de MonitorExportacao (mesmo caminho do MonitorFechamento), pois
 * o MEPedido consulta PEDIDO e TITULO e não serve para movimentação de disponíveis.
 * @constructor
 */
function MonitorCaixaGemco() {
    MonitorExportacao.apply(this);
    this.log = [];
}
inherits(MonitorCaixaGemco, MonitorExportacao);

/* ------------------------------------------------------------------------- */
/* Constantes                                                                */
/* ------------------------------------------------------------------------- */

/** Classe da tabela MOVDISPO na ILOG (Movimentação de Disponíveis). */
MonitorCaixaGemco.TABELA_MOVDISPO = -2008888000;

/** Operação origem "Transferência" das movimentações de disponíveis. */
MonitorCaixaGemco.OPERACAO_ORIGEM_TRANSFERENCIA = -1897050898;

/** Operação origem "Baixa de Títulos" das movimentações de disponíveis (pagamento da despesa). */
MonitorCaixaGemco.OPERACAO_ORIGEM_BAIXA_TITULOS = -1897050902;

/** Classe dos disponíveis do tipo caixa: só despesa paga com dinheiro de um caixa é exportada. */
MonitorCaixaGemco.CLASSE_CAIXAS = -2007877800;

/** Classe dos pedidos de despesa (Provisão de Despesa e filhas). */
MonitorCaixaGemco.CLASSE_PEDIDO_DESPESA = -1899999754;

/** Classe do EVENTO que liga o pagamento (MOVDISPO) ao pedido baixado (CRPEDIDO). */
MonitorCaixaGemco.CLASSE_EVENTO_BAIXA_PEDIDO = -1897053271;

/**
 * Tipos de documento aceitos como dinheiro na MOVDISPO.TIPO.
 * O PDV grava o tipo recebido em preparaJsonSangriaSuprimento, que só aceita
 * -1899931623 (DH de título); outras rotinas do Store gravam -1897048580 (DH de MovDispo).
 */
MonitorCaixaGemco.TIPOS_DINHEIRO = [
    -1897048580, /* DH (MovDispo) */
    -1899931623 /* DH (Título) */
];

/**
 * Dias para trás (a partir de hoje, 00:00) relidos por data de emissão em toda execução,
 * além da janela de versão. Cobre a operação gravada com versão menor que a já lida.
 */
MonitorCaixaGemco.DIAS_REVISAO = 1;

/** Classes de EVENTO do Store consideradas nesta fase. */
MonitorCaixaGemco.ClassesEvento = function () { };
MonitorCaixaGemco.ClassesEvento.SANGRIA = -1896047573; /* Sangria */
MonitorCaixaGemco.ClassesEvento.SANGRIA_FINALIZACAO_PERIODO = -1896045259; /* Sangria/Finalização de período */
MonitorCaixaGemco.ClassesEvento.SUPRIMENTO_INICIALIZACAO_PERIODO = -1896045258; /* Suprimento/Inicialização período */

/** Valores do campo "evento" do payload. */
MonitorCaixaGemco.Evento = function () { };
MonitorCaixaGemco.Evento.SANGRIA = 'CAIXA_SANGRIA';
MonitorCaixaGemco.Evento.FUNDO_TROCO = 'CAIXA_FUNDO_TROCO';
MonitorCaixaGemco.Evento.SOBRA = 'CAIXA_SOBRA';
MonitorCaixaGemco.Evento.FALTA = 'CAIXA_FALTA';
MonitorCaixaGemco.Evento.DESPESA = 'CAIXA_DESPESA';

/**
 * Início do histórico da MOVDISPO gravada pela conferência cega quando o valor digitado
 * difere do sistema (RegraConferenciaCegaCaixa._preparaMovimentacaoParaFinalizacao).
 * Na linha do caixa, valor positivo é sobra e negativo é falta (diferença = digitado - sistema).
 * No terminal clássico (OperacaoCaixa) não há EVENTO de caixa; no Supermercado/Fortes PDV o
 * ajuste passa por sangria/suprimento e ganha EVENTO Sangria (falta) ou Suprimento (sobra).
 * Por isso a divergência é reconhecida pelo histórico, antes da classe do evento.
 */
MonitorCaixaGemco.PREFIXO_HISTORICO_DIVERGENCIA_CONFERENCIA_CEGA = 'Divergência de Conferência Cega (';

/**
 * Início do histórico gravado pelas sangrias/suprimentos automáticos que acertam
 * divergência na edição da conferência cega (RegraConferenciaCegaCaixa.preparaSchedulerSangriaSuprimento).
 * Essas movimentações ficam fora nesta fase.
 */
MonitorCaixaGemco.PREFIXO_HISTORICO_CONFERENCIA_CEGA = 'Edição de Conferência Cega (';

/** Status e ações da tabela INTEGRACAO (mesmos valores do MEPedido). */
MonitorCaixaGemco.STATUS_PENDENTE = -1896982979; /* Pendente */
MonitorCaixaGemco.STATUS_FALHA = -1896953311; /* Falha no processamento */
MonitorCaixaGemco.ACAO_REGISTRO_INSERIDO = -1898145932; /* Registro inserido */

/* ------------------------------------------------------------------------- */
/* Getters usados pelo MonitorExportacao                                     */
/* ------------------------------------------------------------------------- */

/**
 * Classe do evento de controle de versão deste monitor (isolada das vendas e transferências).
 * @returns {number}
 */
MonitorCaixaGemco.prototype.getClasseEvento = function () {
    return ConstGemcoIntegracao.Eventos.CAIXA;
};

/**
 * Classe dos registros de INTEGRACAO gerados por este monitor.
 * @returns {number}
 */
MonitorCaixaGemco.prototype.getClasseIntegracao = function () {
    return ConstGemcoIntegracao.Integracao.EXPORTACAO_EVENTOS_CAIXA;
};

/**
 * @returns {string}
 */
MonitorCaixaGemco.prototype.getNomeTabelaExportacao = function () {
    return 'INTEGRACAO';
};

/**
 * Estabelecimentos cujos caixas são exportados, cada um com a sua data de corte: nenhuma operação
 * de um estabelecimento com emissão anterior à data dele é exportada, nem na primeira carga nem quando
 * uma movimentação antiga for alterada depois. Vem da classe ESTABELECIMENTOS_CAIXA (tabela VINCULA,
 * campos ESTABELECI e DATA), lida pelo cache uma vez por execução. Sem registros, nada é exportado.
 * @returns {Object[]} Itens no formato { estabelecimento: number, dataCorte: Date }.
 * @throws {Error} Quando um registro está sem estabelecimento ou sem data de corte.
 */
MonitorCaixaGemco.prototype.getLojasCaixa = function () {
    if (!this._lojasCaixa) {
        var lojas = [];
        var registros = classes.getCachedDataSet(ConstGemcoIntegracao.Classes.ESTABELECIMENTOS_CAIXA);
        for (registros.first(); !registros.eof; registros.next()) {
            var estabelecimento = registros.num('ESTABELECI');
            var dataCorte = registros.date('DATA');
            if (!estabelecimento || !dataCorte) {
                throw new Error(
                    'Estabelecimento do caixa sem estabelecimento ou sem data de corte (registro ' +
                    registros.num('CHAVE') + '). Corrija na tela Configurações Gemco Integração.'
                );
            }
            lojas.push({ estabelecimento: estabelecimento, dataCorte: dataCorte });
        }
        this._lojasCaixa = lojas;
    }
    return this._lojasCaixa;
};

/**
 * Chaves dos estabelecimentos configurados (ver getLojasCaixa).
 * @returns {number[]}
 */
MonitorCaixaGemco.prototype.getEstabelecimentos = function () {
    return this.getLojasCaixa().map(function (loja) {
        return loja.estabelecimento;
    });
};

/**
 * Menor data de corte entre os estabelecimentos. Usada só pela classe base para localizar a última
 * marca de versão; o filtro de emissão de cada estabelecimento é feito em internoPreparaSqlMovimentacoes.
 * @returns {Date} Menor data de corte, ou null quando não há estabelecimento configurado.
 */
MonitorCaixaGemco.prototype.getDataLimiteConsultaInicial = function () {
    var menor = null;
    this.getLojasCaixa().forEach(function (loja) {
        if (!menor || loja.dataCorte.getTime() < menor.getTime()) {
            menor = loja.dataCorte;
        }
    });
    return menor;
};

/**
 * Classes de EVENTO do Store exportadas nesta fase. Suprimento avulso, Saque Way Up
 * e demais classes ficam de fora (comparação exata, sem classes filhas).
 * @returns {number[]}
 */
MonitorCaixaGemco.prototype.getClassesEventoCaixa = function () {
    return [
        MonitorCaixaGemco.ClassesEvento.SANGRIA,
        MonitorCaixaGemco.ClassesEvento.SANGRIA_FINALIZACAO_PERIODO,
        MonitorCaixaGemco.ClassesEvento.SUPRIMENTO_INICIALIZACAO_PERIODO
    ];
};

/**
 * Indica se as sangrias/suprimentos de acerto da conferência cega devem ser ignorados.
 * @returns {boolean}
 */
MonitorCaixaGemco.prototype.getIgnoraAcertosConferenciaCega = function () {
    return true;
};

/**
 * Indica se a divergência da conferência cega é exportada como sobra (CAIXA_SOBRA)
 * ou falta (CAIXA_FALTA). Só gera registro em loja que usa a conferência cega.
 * @returns {boolean}
 */
MonitorCaixaGemco.prototype.getExportaDivergenciasConferenciaCega = function () {
    return true;
};

/**
 * Indica se as despesas pagas com dinheiro do caixa são exportadas (CAIXA_DESPESA): pedido de Provisão
 * de Despesa baixado em dinheiro de um disponível do tipo caixa, no PDV ou pela retaguarda.
 * @returns {boolean}
 */
MonitorCaixaGemco.prototype.getExportaDespesas = function () {
    return true;
};

/* ------------------------------------------------------------------------- */
/* Especializações do MonitorExportacao                                      */
/* ------------------------------------------------------------------------- */

/**
 * Versão atual das alterações da MOVDISPO na ILOG. Limita a janela da consulta,
 * para que gravações que terminarem durante a execução entrem na próxima.
 * @param {Object} dados
 * @returns {Object} Objeto com o DataSet "movdispo" (campo VERSAO).
 */
// eslint-disable-next-line no-unused-vars
MonitorCaixaGemco.prototype.internoConsultaVersaoAtual = function (dados) {
    return {
        movdispo: database.query(
            'select MAX(IVERSION) as VERSAO from ILOG where ITABLECLASS = ' +
            MonitorCaixaGemco.TABELA_MOVDISPO + ' /* Movimentação de Disponíveis */'
        )
    };
};

/**
 * Observação do evento de controle: guarda a versão da MOVDISPO até onde foi lido e a data de corte
 * de cada estabelecimento já acompanhado (para identificar lojas incluídas ou antecipadas depois).
 * @param {Object} dados
 * @param {Object} dados.versaoAtual Retorno de internoConsultaVersaoAtual.
 * @returns {string} JSON no formato {"movdispo":{"versao":N},"lojas":{"<estabelecimento>":<data em ms>}}.
 */
MonitorCaixaGemco.prototype.internoObtemObservacaoEvento = function (dados) {
    var lojas = {};
    this.getLojasCaixa().forEach(function (loja) {
        lojas[loja.estabelecimento] = loja.dataCorte.getTime();
    });
    return JSON.stringify({
        movdispo: { versao: dados.versaoAtual.movdispo.versao },
        lojas: lojas
    });
};

/**
 * Consulta as sangrias, fundos de troco e sobras/faltas alterados desde a última versão exportada
 * (mais a janela de revisão por emissão) e prepara os registros de INTEGRACAO. Estabelecimentos
 * incluídos depois da última marca, ou com a data de corte antecipada, são lidos desde a data de corte.
 * @param {Object} dados Estrutura criada por MonitorExportacao.consulta.
 * @returns {Object} dados, com "movimentacoes" e "exportacao" preenchidos.
 * @throws {Error} Quando as chaves de ConstGemcoIntegracao não foram preenchidas ou a configuração
 * dos estabelecimentos do caixa é inválida.
 */
MonitorCaixaGemco.prototype.internoConsulta = function (dados) {
    this._validaConfiguracao();
    dados = MonitorExportacao.prototype.internoConsulta.apply(this, arguments);

    var lojas = this.getLojasCaixa();
    if (!lojas.length) {
        this.log.push(
            'Nenhum estabelecimento informado em "Estabelecimentos do caixa" ' +
            '(tela Configurações Gemco Integração). Nada a exportar.'
        );
        dados.movimentacoes = null;
        return dados;
    }

    var ultimaVersao = dados.ultimoEvento.isEmpty ? null : JSON.parse(dados.ultimoEvento.observacao);
    var versaoInicial = ultimaVersao && ultimaVersao.movdispo ? ultimaVersao.movdispo.versao : null;
    var versaoFinal = dados.versaoAtual.movdispo.versao;

    if (versaoFinal === null || versaoFinal === undefined) {
        this.log.push(
            'Aviso: a ILOG não tem versão para a MOVDISPO (' + MonitorCaixaGemco.TABELA_MOVDISPO +
            '). A consulta será feita só pelas datas de corte.'
        );
    }

    var separacao = this._separaLojasPorCarga(lojas, ultimaVersao);
    if (versaoInicial !== null && versaoInicial !== undefined && separacao.cargaInicial.length) {
        this.log.push(
            'Estabelecimentos lidos desde a data de corte (novos ou com a data antecipada): ' +
            separacao.cargaInicial.map(function (loja) { return loja.estabelecimento; }).join(', ') + '.'
        );
    }

    var filtros = {
        versaoInicial: versaoInicial,
        versaoFinal: versaoFinal,
        dataRevisao: this._calculaDataRevisao(),
        lojas: separacao.lidas,
        lojasCargaInicial: separacao.cargaInicial
    };

    dados.movimentacoes = database.query(this.internoPreparaSqlMovimentacoes(filtros));
    this.preparaMovimentacoesParaExportacao(dados);

    if (this.getExportaDespesas()) {
        dados.despesas = database.query(this.internoPreparaSqlDespesas(filtros));
        this.preparaDespesasParaExportacao(dados);
    }

    /*
     * Fase 4 (não implementado): estorno/remoção de sangria ou fundo de troco.
     * Entraria aqui, consultando as remoções da MOVDISPO pela ILOG com
     * this._preparaSqlRemocoes({
     *     tabela: MonitorCaixaGemco.TABELA_MOVDISPO,
     *     ultimaVersao: versaoInicial,
     *     versaoAtual: versaoFinal,
     *     nomeTabelaExportacao: 'INTEGRACAO',
     *     classeExportacao: this.getClasseIntegracao(),
     *     acaoExportacao: MonitorCaixaGemco.ACAO_REGISTRO_INSERIDO,
     *     nomeCampoTabelaExportacao: 'CRPEDIDO'
     * })
     * e gerando um registro com evento próprio (ex.: CAIXA_ESTORNO), também deduplicado por CRPEDIDO.
     */

    return dados;
};

/**
 * Grava a fila e o evento de controle somente quando há algo a exportar
 * (mesmo comportamento do MEPedido.internoGrava).
 * @param {Object} dados
 * @param {DataSet} dados.exportacao
 * @param {DataSet} dados.evento
 * @returns {number} Versão gravada, ou null quando não havia registros.
 */
MonitorCaixaGemco.prototype.internoGrava = function (dados) {
    if (!dados.exportacao || dados.exportacao.isEmpty) {
        return null;
    }
    return database.applyUpdates([dados.exportacao, dados.evento]);
};

/* ------------------------------------------------------------------------- */
/* Consulta e preparação                                                     */
/* ------------------------------------------------------------------------- */

/**
 * Monta o SQL das linhas de caixa das sangrias, fundos de troco e sobras/faltas em dinheiro.
 * Informe chCriacao para buscar uma operação específica (reprocessamento).
 * Sem ele, a consulta sempre respeita os estabelecimentos e a data de corte de cada um e lê:
 * - na primeira carga (sem versão anterior) e para lojasCargaInicial: tudo desde a data de corte;
 * - para lojas: as versões novas (versaoInicial, versaoFinal] e, num bloco disjunto
 *   (VERSAO <= versaoInicial), o que foi emitido desde dataRevisao.
 * @param {Object} filtros
 * @param {number} [filtros.versaoInicial] Última versão já lida (exclusiva).
 * @param {number} [filtros.versaoFinal] Versão atual (inclusiva).
 * @param {Date} [filtros.dataRevisao] Emissão a partir da qual as versões antigas são relidas.
 * @param {Object[]} [filtros.lojas] Estabelecimentos já acompanhados pela marca de versão.
 * @param {Object[]} [filtros.lojasCargaInicial] Estabelecimentos lidos desde a data de corte, sem versão inicial.
 * @param {number} [filtros.chCriacao]
 * @returns {string}
 * @throws {Error} Quando nenhum estabelecimento é informado (fora do reprocessamento).
 */
MonitorCaixaGemco.prototype.internoPreparaSqlMovimentacoes = function (filtros) {
    var select = 'select m.CHAVE, m.CHCRIACAO, m.EMISSAO, m.EMISSAOH, m.VALOR, m.TIPO,' +
        ' m.CAIXA, m.DISPONIVEL, m.ESTABELECI, m.HISTORICO, m.PESSOA,' +
        ' m.CHCONFERENCIACEGA, m.VERSAO,' +
        ' e.CHAVE as CHAVEEVENTO, e.CLASSE as CLASSEEVENTO,' +
        ' e.AGENTE as AGENTEEVENTO, e.USUARIO as USUARIOEVENTO' +
        ' from MOVDISPO m' +
        ' left join EVENTO e on e.CHCRIACAO = m.CHCRIACAO' +
        queryUtilities.clauseWhereOfKeys('and', 'e.CLASSE', this.getClassesEventoCaixa());

    /*
     * OPERACAOORIGEM fica no nível de cima do where: a divergência é gravada pelo mesmo
     * StoreTransferenciaDisponivel.transferenciaLoja das sangrias. Sem ele, cada linha de
     * baixa de venda em dinheiro do caixa (DISPONIVEL = CAIXA, TIPO DH) entra no left join.
     */
    var where = ' where m.OPERACAOORIGEM = ' + MonitorCaixaGemco.OPERACAO_ORIGEM_TRANSFERENCIA +
        ' and m.DISPONIVEL = m.CAIXA' +
        ' and m.TITULOBXPARCIAL is null' +
        ' and m.PESSOACONTRATO is null' +
        queryUtilities.clauseWhereOfKeys('and', 'm.TIPO', MonitorCaixaGemco.TIPOS_DINHEIRO);

    if (this.getExportaDivergenciasConferenciaCega()) {
        where += " and (e.CHAVE is not null or m.HISTORICO like '" +
            MonitorCaixaGemco.PREFIXO_HISTORICO_DIVERGENCIA_CONFERENCIA_CEGA + "%')";
    } else {
        where += ' and e.CHAVE is not null';
    }

    if (this.getIgnoraAcertosConferenciaCega()) {
        where += " and (m.HISTORICO is null or m.HISTORICO not like '" +
            MonitorCaixaGemco.PREFIXO_HISTORICO_CONFERENCIA_CEGA + "%')";
    }

    if (filtros.chCriacao) {
        return select + where + queryUtilities.clauseWhere('and', 'm.CHCRIACAO', '=', filtros.chCriacao);
    }

    return this._aplicaJanelasConsulta(select, where, filtros);
};

/**
 * Monta o SQL dos pagamentos de despesa com dinheiro do caixa (CAIXA_DESPESA): MOVDISPO de "Baixa de Títulos"
 * com saída em dinheiro, ligada pelo EVENTO de baixa de pedido a um pedido de Provisão de Despesa. A conferência
 * de que o disponível é um caixa é feita na preparação (cadastro de entidades lido pelo cache, não por SQL).
 * QTDEPEDIDOS conta os pedidos (de qualquer classe) baixados pela mesma operação, para recusar baixa em lote.
 * Mesmas janelas de versão e data de corte por estabelecimento das movimentações (ver _aplicaJanelasConsulta).
 * @param {Object} filtros Mesmos filtros de internoPreparaSqlMovimentacoes.
 * @returns {string}
 * @throws {Error} Quando nenhum estabelecimento é informado (fora do reprocessamento).
 */
MonitorCaixaGemco.prototype.internoPreparaSqlDespesas = function (filtros) {
    var classesEvento = keysUtilities.getChildrenFromClassesKeys(MonitorCaixaGemco.CLASSE_EVENTO_BAIXA_PEDIDO);
    var classesPedido = keysUtilities.getChildrenFromClassesKeys(MonitorCaixaGemco.CLASSE_PEDIDO_DESPESA);

    var select = 'select m.CHAVE, m.CHCRIACAO, m.EMISSAO, m.EMISSAOH, m.VALOR, m.TIPO,' +
        ' m.CAIXA, m.DISPONIVEL, m.ESTABELECI, m.HISTORICO, m.PESSOA, m.VERSAO,' +
        ' e.CRPEDIDO as CRPEDIDOBAIXA, e.USUARIO as USUARIOEVENTO,' +
        ' (select count(distinct e2.CRPEDIDO) from EVENTO e2 where e2.CHCRIACAO = m.CHCRIACAO' +
        queryUtilities.clauseWhereOfKeys('and', 'e2.CLASSE', classesEvento) + ') as QTDEPEDIDOS' +
        ' from MOVDISPO m' +
        ' inner join EVENTO e on e.CHCRIACAO = m.CHCRIACAO' +
        queryUtilities.clauseWhereOfKeys('and', 'e.CLASSE', classesEvento);

    var where = ' where m.OPERACAOORIGEM = ' + MonitorCaixaGemco.OPERACAO_ORIGEM_BAIXA_TITULOS +
        ' and m.VALOR < 0' +
        queryUtilities.clauseWhereOfKeys('and', 'm.TIPO', MonitorCaixaGemco.TIPOS_DINHEIRO) +
        ' and exists (select 1 from PEDIDO p where p.CHCRIACAO = e.CRPEDIDO' +
        queryUtilities.clauseWhereOfKeys('and', 'p.CLASSE', classesPedido) + ')';

    if (filtros.chCriacao) {
        return select + where + queryUtilities.clauseWhere('and', 'm.CHCRIACAO', '=', filtros.chCriacao);
    }

    return this._aplicaJanelasConsulta(select, where, filtros);
};

/**
 * Aplica ao SQL as janelas de versão da MOVDISPO e a data de corte de cada estabelecimento:
 * - na primeira carga (sem versão anterior) e para lojasCargaInicial: tudo desde a data de corte;
 * - para lojas: as versões novas (versaoInicial, versaoFinal] e, num bloco disjunto
 *   (VERSAO <= versaoInicial), o que foi emitido desde dataRevisao.
 * @param {string} select Trecho select/from (alias m para a MOVDISPO).
 * @param {string} where Trecho where já iniciado.
 * @param {Object} filtros Ver internoPreparaSqlMovimentacoes.
 * @returns {string} SQL final (blocos unidos por union all).
 * @throws {Error} Quando nenhum estabelecimento é informado.
 * @private
 */
MonitorCaixaGemco.prototype._aplicaJanelasConsulta = function (select, where, filtros) {
    var lojas = filtros.lojas || [];
    var lojasCargaInicial = filtros.lojasCargaInicial || [];
    if (!lojas.length && !lojasCargaInicial.length) {
        throw new Error('Nenhum estabelecimento informado para a consulta das operações de caixa.');
    }

    var temVersaoFinal = filtros.versaoFinal !== null && filtros.versaoFinal !== undefined;
    var temVersaoInicial = filtros.versaoInicial !== null && filtros.versaoInicial !== undefined;
    if (temVersaoFinal) {
        where += ' and m.VERSAO <= ' + filtros.versaoFinal;
    }
    if (!temVersaoInicial) {
        /* Primeira carga: todos desde a data de corte. */
        lojasCargaInicial = lojasCargaInicial.concat(lojas);
        lojas = [];
    }

    var partes = [];
    if (lojas.length) {
        var whereLojas = where + this._preparaFiltroLojas(lojas);
        partes.push(select + whereLojas + ' and m.VERSAO > ' + filtros.versaoInicial);
        if (filtros.dataRevisao) {
            partes.push(select + whereLojas +
                ' and m.VERSAO <= ' + filtros.versaoInicial +
                ' and m.EMISSAO >= ' + filtros.dataRevisao.toSqlString('MM/DD/YYYY'));
        }
    }
    if (lojasCargaInicial.length) {
        partes.push(select + where + this._preparaFiltroLojas(lojasCargaInicial));
    }

    /* Blocos disjuntos (faixa de versão ou estabelecimentos diferentes): union all não duplica linhas. */
    return partes.join(' union all ');
};

/**
 * Filtro "(loja A e emissão >= data A) or (loja B ...)" dos estabelecimentos informados.
 * @param {Object[]} lojas Itens de getLojasCaixa.
 * @returns {string} Trecho iniciado por " and (".
 * @private
 */
MonitorCaixaGemco.prototype._preparaFiltroLojas = function (lojas) {
    return ' and (' + lojas.map(function (loja) {
        return '(m.ESTABELECI = ' + Number(loja.estabelecimento) +
            ' and m.EMISSAO >= ' + loja.dataCorte.toSqlString('MM/DD/YYYY') + ')';
    }).join(' or ') + ')';
};

/**
 * Separa os estabelecimentos já acompanhados pela marca de versão dos que precisam ser lidos desde
 * a data de corte: incluídos depois da última marca ou com a data de corte antecipada. Marca gravada
 * antes desta versão (sem "lojas" na observação) considera todos já acompanhados.
 * @param {Object[]} lojas Retorno de getLojasCaixa.
 * @param {Object} ultimaVersao Observação do último evento de controle, ou null.
 * @returns {Object} { lidas: Object[], cargaInicial: Object[] }.
 * @private
 */
MonitorCaixaGemco.prototype._separaLojasPorCarga = function (lojas, ultimaVersao) {
    var resultado = { lidas: [], cargaInicial: [] };
    var marcadas = ultimaVersao ? ultimaVersao.lojas : null;
    lojas.forEach(function (loja) {
        var dataMarcada = marcadas ? marcadas[loja.estabelecimento] : null;
        if (!marcadas || (dataMarcada && dataMarcada <= loja.dataCorte.getTime())) {
            resultado.lidas.push(loja);
        } else {
            resultado.cargaInicial.push(loja);
        }
    });
    return resultado;
};

/**
 * Cria um registro de INTEGRACAO por operação (CRPEDIDO = CHCRIACAO da MOVDISPO),
 * ignorando as que já têm registro da mesma classe de integração, em qualquer status.
 * Erros na montagem do payload geram o registro com status "Falha no processamento".
 * @param {Object} dados
 * @param {DataSet} dados.movimentacoes Retorno de internoPreparaSqlMovimentacoes.
 * @param {DataSet} dados.exportacao Estrutura da tabela INTEGRACAO.
 */
MonitorCaixaGemco.prototype.preparaMovimentacoesParaExportacao = function (dados) {
    var movimentacoes = dados.movimentacoes;
    var integracao = dados.exportacao;

    if (!movimentacoes || movimentacoes.isEmpty) {
        return;
    }

    movimentacoes.indexFieldNames = 'CHCRIACAO;CHAVEEVENTO';

    var chaves = [];
    var vistos = {};
    for (movimentacoes.first(); !movimentacoes.eof; movimentacoes.next()) {
        var chave = movimentacoes.num('CHCRIACAO');
        if (!vistos[chave]) {
            vistos[chave] = true;
            chaves.push(chave);
        }
    }

    var exportados = this._consultaIntegracoesExistentes(chaves);
    var processados = {};

    for (movimentacoes.first(); !movimentacoes.eof; movimentacoes.next()) {
        var chCriacao = movimentacoes.num('CHCRIACAO');
        if (processados[chCriacao] || exportados[chCriacao]) {
            continue;
        }
        processados[chCriacao] = true;

        integracao.append();
        integracao.classe = this.getClasseIntegracao();
        integracao.acao = MonitorCaixaGemco.ACAO_REGISTRO_INSERIDO;
        integracao.crpedido = chCriacao;
        integracao.datainclusao = dbCache.dbDate;
        integracao.horainclusao = dbCache.dbDate.toString('HH:MM:SS');
        try {
            integracao.dadospedido = this.internoPreparaJsonMovimentacao(movimentacoes);
            integracao.status = MonitorCaixaGemco.STATUS_PENDENTE;
        } catch (error) {
            integracao.status = MonitorCaixaGemco.STATUS_FALHA;
            integracao.mensagemerro = error.message;
            this.log.push('>>> Falha ao preparar a operação de caixa ' + chCriacao + ': ' + error.message);
        }
        integracao.post();
    }
};

/**
 * Cria um registro de INTEGRACAO por pagamento de despesa (CRPEDIDO = CHCRIACAO da MOVDISPO), ignorando os que já têm
 * registro da mesma classe de integração e os que não tiraram dinheiro de um caixa (ex.: pagos só por conta bancária).
 * Erros na montagem do payload geram o registro com status "Falha no processamento".
 * @param {Object} dados
 * @param {DataSet} dados.despesas Retorno de internoPreparaSqlDespesas.
 * @param {DataSet} dados.exportacao Estrutura da tabela INTEGRACAO.
 */
MonitorCaixaGemco.prototype.preparaDespesasParaExportacao = function (dados) {
    var despesas = dados.despesas;
    var integracao = dados.exportacao;

    if (!despesas || despesas.isEmpty) {
        return;
    }

    var grupos = this._agrupaDespesas(despesas);
    var exportados = this._consultaIntegracoesExistentes(grupos.map(function (grupo) {
        return grupo.chCriacao;
    }));

    var elegiveis = [];
    var pedidos = [];
    var ignorados = 0;
    grupos.forEach(function (grupo) {
        if (exportados[grupo.chCriacao]) {
            return;
        }
        if (!grupo.linhasCaixa.length) {
            /* Não saiu dinheiro de um caixa (ex.: conta bancária): não é saída do caixa da loja. */
            ignorados++;
            return;
        }
        elegiveis.push(grupo);
        pedidos = pedidos.concat(grupo.pedidos);
    });
    if (ignorados) {
        this.log.push(ignorados + ' pagamento(s) de despesa sem saída de caixa ignorado(s).');
    }

    var itensPedidos = this._consultaItensPedidos(pedidos);

    elegiveis.forEach(function (grupo) {
        integracao.append();
        integracao.classe = this.getClasseIntegracao();
        integracao.acao = MonitorCaixaGemco.ACAO_REGISTRO_INSERIDO;
        integracao.crpedido = grupo.chCriacao;
        integracao.datainclusao = dbCache.dbDate;
        integracao.horainclusao = dbCache.dbDate.toString('HH:MM:SS');
        try {
            integracao.dadospedido = this.internoPreparaJsonDespesa(grupo, itensPedidos[grupo.pedidos[0]] || []);
            integracao.status = MonitorCaixaGemco.STATUS_PENDENTE;
        } catch (error) {
            integracao.status = MonitorCaixaGemco.STATUS_FALHA;
            integracao.mensagemerro = error.message;
            this.log.push('>>> Falha ao preparar a despesa de caixa ' + grupo.chCriacao + ': ' + error.message);
        }
        integracao.post();
    }, this);
};

/**
 * Monta o payload (array JSON com 1 objeto) de um pagamento de despesa agrupado por _agrupaDespesas.
 * O caixa é o disponível de onde saiu o dinheiro (lançamento pelo PDV ou pela retaguarda).
 * @param {Object} grupo Item de _agrupaDespesas.
 * @param {Object[]} itens Itens ativos do pedido de despesa ({ recurso, total }).
 * @returns {string} JSON no formato lido pelo ExportadorGemcoIntegracao.
 * @throws {Error} Quando a baixa tem mais de uma linha de caixa ou mais de um pedido, o pedido não tem itens ou tem
 * mais de um tipo de despesa, ou faltam dados obrigatórios.
 */
MonitorCaixaGemco.prototype.internoPreparaJsonDespesa = function (grupo, itens) {
    var chCriacao = grupo.chCriacao;

    if (grupo.linhasCaixa.length !== 1) {
        throw new Error('Despesa de caixa ' + chCriacao + ' com ' + grupo.linhasCaixa.length +
            ' linhas de caixa na mesma baixa. Baixe a despesa com um único caixa para enviar ao Gemco.');
    }
    if (grupo.qtdePedidos > 1 || grupo.pedidos.length !== 1) {
        throw new Error('Despesa de caixa ' + chCriacao + ': o pagamento baixou ' +
            Math.max(grupo.qtdePedidos, grupo.pedidos.length) +
            ' pedidos. Baixe cada despesa em uma operação separada para enviar ao Gemco.');
    }

    var linha = grupo.linhasCaixa[0];
    var chPedido = grupo.pedidos[0];

    var recursos = {};
    var listaRecursos = [];
    itens.forEach(function (item) {
        if (item.recurso && !recursos[item.recurso]) {
            recursos[item.recurso] = true;
            listaRecursos.push(item.recurso);
        }
    });
    if (!listaRecursos.length) {
        throw new Error('Despesa de caixa ' + chCriacao + ' sem item ativo no pedido ' + chPedido + '.');
    }
    if (listaRecursos.length > 1) {
        throw new Error('Despesa de caixa ' + chCriacao + ': o pedido ' + chPedido +
            ' tem mais de um tipo de despesa. Lance uma despesa por tipo para enviar ao Gemco.');
    }

    var recurso = listaRecursos[0];
    var codigoDespesa = DBKey.from(recurso).str('CODIGO');
    if (!codigoDespesa || !linha.valor || linha.valor > 0 || !linha.estabelecimento || !linha.disponivel || !linha.emissao) {
        throw new Error(
            'Despesa de caixa ' + chCriacao + ' sem código da despesa, valor de saída, estabelecimento, caixa ou emissão.'
        );
    }

    var payload = {
        evento: MonitorCaixaGemco.Evento.DESPESA,
        chCriacao: chCriacao,
        estabelecimento: linha.estabelecimento,
        caixaFikon: linha.disponivel,
        codigoCaixaFikon: DBKey.from(linha.disponivel).str('CODIGO'),
        valorCaixa: Math.round(Math.abs(linha.valor) * 100) / 100,
        formaPagamento: 'DH',
        dataHoraOperacao: this._formataDataHora(linha.emissao, linha.emissaoH),
        /* Na Baixa de Títulos a PESSOA da MOVDISPO pode ser a do título (fornecedor): o operador é quem baixou. */
        operador: this._obtemNomeEntidade(linha.usuarioEvento || linha.pessoa),
        autorizador: null,
        historico: linha.historico,
        codigoDespesa: codigoDespesa,
        nomeDespesa: DBKey.from(recurso).str('NOME'),
        chPedidoDespesa: chPedido,
        fechamento: false,
        numero: String(chCriacao),
        dataProcessamentoWebook: dbCache.dbDate.toISOString()
    };

    this.log.push(
        '>>> Despesa de caixa preparada: ' + chCriacao +
        ' | Despesa: ' + payload.codigoDespesa +
        ' | Caixa: ' + payload.codigoCaixaFikon +
        ' | Valor: ' + payload.valorCaixa
    );

    return JSON.stringify([payload]);
};

/**
 * Agrupa as linhas da consulta de despesas por pagamento (CHCRIACAO da MOVDISPO). Uma baixa pode ter várias
 * linhas: um EVENTO por título baixado (um ou mais pedidos) e uma MOVDISPO por disponível (ex.: parte no caixa,
 * parte no banco). Só as MOVDISPO cujo disponível é um caixa entram em linhasCaixa.
 * @param {DataSet} despesas Retorno de internoPreparaSqlDespesas.
 * @returns {Object[]} Itens { chCriacao, linhasCaixa: Object[], pedidos: number[], qtdePedidos: number }.
 * @private
 */
MonitorCaixaGemco.prototype._agrupaDespesas = function (despesas) {
    var grupos = [];
    var porChCriacao = {};

    despesas.indexFieldNames = 'CHCRIACAO;CHAVE';
    for (despesas.first(); !despesas.eof; despesas.next()) {
        var chCriacao = despesas.num('CHCRIACAO');
        var grupo = porChCriacao[chCriacao];
        if (!grupo) {
            grupo = {
                chCriacao: chCriacao,
                linhasCaixa: [],
                pedidos: [],
                qtdePedidos: 0,
                _linhas: {},
                _pedidos: {}
            };
            porChCriacao[chCriacao] = grupo;
            grupos.push(grupo);
        }

        grupo.qtdePedidos = Math.max(grupo.qtdePedidos, despesas.num('QTDEPEDIDOS'));

        var pedido = despesas.num('CRPEDIDOBAIXA');
        if (pedido && !grupo._pedidos[pedido]) {
            grupo._pedidos[pedido] = true;
            grupo.pedidos.push(pedido);
        }

        var chave = despesas.num('CHAVE');
        if (!grupo._linhas[chave]) {
            grupo._linhas[chave] = true;
            if (this._ehCaixa(despesas.num('DISPONIVEL'))) {
                grupo.linhasCaixa.push({
                    chave: chave,
                    valor: despesas.num('VALOR'),
                    estabelecimento: despesas.num('ESTABELECI'),
                    disponivel: despesas.num('DISPONIVEL'),
                    emissao: despesas.date('EMISSAO'),
                    emissaoH: despesas.str('EMISSAOH'),
                    historico: despesas.str('HISTORICO') || '',
                    pessoa: despesas.num('PESSOA'),
                    usuarioEvento: despesas.num('USUARIOEVENTO')
                });
            }
        }
    }
    return grupos;
};

/**
 * Monta o payload (array JSON com 1 objeto) da operação em que o DataSet está posicionado.
 * Percorre as linhas do mesmo CHCRIACAO para validar a operação e detectar o fechamento.
 * @param {DataSet} movimentacoes DataSet ordenado por CHCRIACAO, posicionado na 1ª linha da operação.
 * @returns {string} JSON no formato lido pelo ExportadorGemcoIntegracao.
 * @throws {Error} Quando a operação está inconsistente (sinal do valor, classes ou dados obrigatórios).
 */
MonitorCaixaGemco.prototype.internoPreparaJsonMovimentacao = function (movimentacoes) {
    var chCriacao = movimentacoes.num('CHCRIACAO');
    var chaveMovimentacao = movimentacoes.num('CHAVE');
    var historico = movimentacoes.str('HISTORICO') || '';
    /* A divergência é reconhecida pelo histórico, com ou sem EVENTO (no Supermercado/Fortes PDV
       a falta chega com EVENTO Sangria e não pode virar CAIXA_SANGRIA). */
    var ehDivergencia = this.getExportaDivergenciasConferenciaCega() &&
        historico.indexOf(MonitorCaixaGemco.PREFIXO_HISTORICO_DIVERGENCIA_CONFERENCIA_CEGA) === 0;
    var ehSangria = false;
    var ehFundoTroco = false;
    var fechamento = false;
    var state = movimentacoes.backupState();

    try {
        while (!movimentacoes.eof && movimentacoes.num('CHCRIACAO') === chCriacao) {
            if (movimentacoes.num('CHAVE') !== chaveMovimentacao) {
                throw new Error(
                    'Mais de uma linha de caixa para a mesma operação: ' + chCriacao + '.'
                );
            }
            if (!ehDivergencia) {
                var classeEvento = movimentacoes.num('CLASSEEVENTO');
                if (!classeEvento) {
                    throw new Error(
                        'Operação de caixa sem evento de sangria/suprimento e fora da conferência cega: ' +
                        chCriacao + '.'
                    );
                } else if (classeEvento === MonitorCaixaGemco.ClassesEvento.SUPRIMENTO_INICIALIZACAO_PERIODO) {
                    ehFundoTroco = true;
                } else {
                    ehSangria = true;
                    if (classeEvento === MonitorCaixaGemco.ClassesEvento.SANGRIA_FINALIZACAO_PERIODO) {
                        fechamento = true;
                    }
                }
            }
            movimentacoes.next();
        }
    } finally {
        movimentacoes.restoreState(state);
    }

    if (ehSangria && ehFundoTroco) {
        throw new Error(
            'Operação de caixa com eventos de sangria e de suprimento ao mesmo tempo: ' + chCriacao + '.'
        );
    }

    var valor = movimentacoes.num('VALOR');
    if (!valor || (ehSangria && valor > 0) || (ehFundoTroco && valor < 0)) {
        throw new Error(
            'Valor incompatível com a operação de caixa ' + chCriacao + ': ' + valor + '.'
        );
    }

    var evento;
    if (ehDivergencia) {
        /* Linha do caixa: positivo = entrou dinheiro a mais (sobra); negativo = faltou dinheiro. */
        evento = valor > 0 ? MonitorCaixaGemco.Evento.SOBRA : MonitorCaixaGemco.Evento.FALTA;
    } else {
        evento = ehFundoTroco ? MonitorCaixaGemco.Evento.FUNDO_TROCO : MonitorCaixaGemco.Evento.SANGRIA;
    }

    var estabelecimento = movimentacoes.num('ESTABELECI');
    var caixa = movimentacoes.num('CAIXA');
    var emissao = movimentacoes.date('EMISSAO');
    if (!estabelecimento || !caixa || !emissao) {
        throw new Error(
            'Operação de caixa sem estabelecimento, caixa ou data de emissão: ' + chCriacao + '.'
        );
    }

    var payload = {
        evento: evento,
        chCriacao: chCriacao,
        estabelecimento: estabelecimento,
        caixaFikon: caixa,
        codigoCaixaFikon: DBKey.from(caixa).str('CODIGO'),
        valorCaixa: Math.round(Math.abs(valor) * 100) / 100,
        formaPagamento: 'DH',
        dataHoraOperacao: this._formataDataHora(emissao, movimentacoes.str('EMISSAOH')),
        operador: this._obtemNomeEntidade(
            movimentacoes.num('PESSOA') || movimentacoes.num('USUARIOEVENTO')
        ),
        autorizador: this._obtemNomeEntidade(movimentacoes.num('AGENTEEVENTO')),
        historico: historico,
        fechamento: fechamento,
        numero: String(chCriacao),
        dataProcessamentoWebook: dbCache.dbDate.toISOString()
    };

    this.log.push(
        '>>> Operação de caixa preparada: ' + chCriacao +
        ' | Evento: ' + payload.evento +
        ' | Caixa: ' + payload.codigoCaixaFikon +
        ' | Valor: ' + payload.valorCaixa
    );

    return JSON.stringify([payload]);
};

/**
 * Reconstrói o payload de um registro de INTEGRACAO, sem gravar nem enviar.
 * @param {DataSet} ds Registro de INTEGRACAO posicionado (usa CRPEDIDO).
 * @returns {Object} Objeto com "dadospedido".
 * @throws {Error} Quando a operação não está mais elegível.
 */
MonitorCaixaGemco.prototype.reprocessa = function (ds) {
    var movimentacoes = database.query(this.internoPreparaSqlMovimentacoes({
        chCriacao: ds.num('CRPEDIDO')
    }));

    if (movimentacoes.isEmpty && this.getExportaDespesas()) {
        var grupos = this._agrupaDespesas(database.query(this.internoPreparaSqlDespesas({
            chCriacao: ds.num('CRPEDIDO')
        })));
        if (grupos.length && grupos[0].linhasCaixa.length) {
            var itens = this._consultaItensPedidos(grupos[0].pedidos);
            return {
                dadospedido: this.internoPreparaJsonDespesa(grupos[0], itens[grupos[0].pedidos[0]] || [])
            };
        }
    }

    if (movimentacoes.isEmpty) {
        throw new Error(
            'A operação de caixa ' + ds.num('CRPEDIDO') + ' não está elegível para reprocessamento.'
        );
    }

    movimentacoes.indexFieldNames = 'CHCRIACAO;CHAVEEVENTO';
    movimentacoes.first();

    return {
        dadospedido: this.internoPreparaJsonMovimentacao(movimentacoes)
    };
};

/* ------------------------------------------------------------------------- */
/* Métodos privados                                                          */
/* ------------------------------------------------------------------------- */

/**
 * Lista os CRPEDIDO que já têm registro de INTEGRACAO da classe deste monitor.
 * @param {number[]} chaves CHCRIACAO das operações encontradas.
 * @returns {Object} Mapa CHCRIACAO -> true.
 * @private
 */
MonitorCaixaGemco.prototype._consultaIntegracoesExistentes = function (chaves) {
    var exportados = {};
    if (!chaves.length) {
        return exportados;
    }

    var integracoes = database.query(
        'select CRPEDIDO from INTEGRACAO ' +
        queryUtilities.clauseWhereOfKeys('where', 'CLASSE', [this.getClasseIntegracao()]) +
        queryUtilities.clauseWhereOfKeys('and', 'CRPEDIDO', chaves)
    );

    for (integracoes.first(); !integracoes.eof; integracoes.next()) {
        exportados[integracoes.num('CRPEDIDO')] = true;
    }
    return exportados;
};

/**
 * Itens ativos dos pedidos de despesa (recurso e total), agrupados pelo CHCRIACAO do pedido.
 * @param {number[]} pedidos CHCRIACAO dos pedidos de despesa.
 * @returns {Object} Mapa CHCRIACAO -> [{ recurso: number, total: number }].
 * @private
 */
MonitorCaixaGemco.prototype._consultaItensPedidos = function (pedidos) {
    var mapa = {};
    var chaves = pedidos.filter(function (chave) { return !!chave; });
    if (!chaves.length) {
        return mapa;
    }

    var itens = database.query(
        'select CHCRIACAO, RECURSO, TOTAL from PEDIDO ' +
        queryUtilities.clauseWhereOfKeys('where', 'CHCRIACAO', chaves) +
        ' and CANCELAMEN is null'
    );
    for (itens.first(); !itens.eof; itens.next()) {
        var chCriacao = itens.num('CHCRIACAO');
        (mapa[chCriacao] = mapa[chCriacao] || []).push({
            recurso: itens.num('RECURSO'),
            total: itens.num('TOTAL')
        });
    }
    return mapa;
};

/**
 * Indica se o disponível é um caixa (classe Caixas ou filha), pelo cadastro em cache.
 * @param {number} disponivel Chave do disponível da MOVDISPO.
 * @returns {boolean}
 * @private
 */
MonitorCaixaGemco.prototype._ehCaixa = function (disponivel) {
    if (!disponivel) {
        return false;
    }
    var classe = DBKey.from(disponivel).num('CLASSE');
    return classe === MonitorCaixaGemco.CLASSE_CAIXAS || classes.isChildOf(classe, MonitorCaixaGemco.CLASSE_CAIXAS);
};

/**
 * Início da janela de revisão: hoje às 00:00 menos DIAS_REVISAO dias.
 * @returns {Date}
 * @private
 */
MonitorCaixaGemco.prototype._calculaDataRevisao = function () {
    var data = new Date(dbCache.dbDate.getTime());
    data.setHours(0, 0, 0, 0);
    data.setDate(data.getDate() - MonitorCaixaGemco.DIAS_REVISAO);
    return data;
};

/**
 * Nome da entidade (operador/autorizador) pelo cache.
 * @param {number} chave
 * @returns {string} Nome, ou null quando a chave não foi informada.
 * @private
 */
MonitorCaixaGemco.prototype._obtemNomeEntidade = function (chave) {
    return chave ? DBKey.from(chave).str('NOME') : null;
};

/**
 * Impede a execução enquanto as chaves novas de ConstGemcoIntegracao não forem preenchidas.
 * Os registros dos estabelecimentos são validados na leitura (ver getLojasCaixa).
 * @throws {Error}
 * @private
 */
MonitorCaixaGemco.prototype._validaConfiguracao = function () {
    if (!this.getClasseEvento() || !this.getClasseIntegracao() ||
            !ConstGemcoIntegracao.Classes.ESTABELECIMENTOS_CAIXA) {
        throw new Error(
            'Preencha ConstGemcoIntegracao.Eventos.CAIXA, ' +
            'ConstGemcoIntegracao.Integracao.EXPORTACAO_EVENTOS_CAIXA e ' +
            'ConstGemcoIntegracao.Classes.ESTABELECIMENTOS_CAIXA com as chaves das classes criadas.'
        );
    }
};