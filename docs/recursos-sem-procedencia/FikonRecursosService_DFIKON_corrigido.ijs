/* global IntegracaoRecursoService ConsultaSaldoDeRecurso CupomPromocaoService TipoDeSaldoDeRecurso log OperacaoPedido DocumentStore StoreStatus*/
// __includeOnce(-1896040693); /* CupomPromocaoService.ijs */ Arquivo Antigo feito por AKIN (NÂO APAGAR)
__includeOnce(-1898141865); /* DocumentStore.ijs StoreStatus*/
__includeOnce(-1897005060); /* IntegracaoRecursoService.ijs */
__includeOnce(-1898188604); /* OperacaoPedido.ijs */
__includeOnce(-1890268402); /* CupomPromocaoService.ijs */
__includeOnce(-1896046370); /* StoreStatus.js */
var inherits = require('@nginstack/engine/lib/object/inherits');
var DBKey = require('@nginstack/engine/lib/dbkey/DBKey');
var toSqlString = require('@nginstack/engine/lib/string/toSqlString');
const dbCache = require('@nginstack/engine/context/dbCache');
const database = require('@nginstack/engine/context/database');
const classes = require('@nginstack/engine/context/classes');
const settings = require('@nginstack/engine/lib/settings/GeneralSettings').getInstance();
const SugestaoPedido = require('@innovaro/erp-core/lib/pedido/sugestao/SugestaoPedido');
var queryUtilities = require('@nginstack/engine/context/queryUtilities');
var keysUtilities = require('@nginstack/engine/context/keysUtilities');


/**
 * Serviço responsável por buscar recursos e processar cálculos de preços promocionais (De/Por)
 * integrando-se diretamente com o motor de precificação nativo do ERP.
 * @constructor
 * @extends IntegracaoRecursoService
 */
function FikonRecursosService() {
    IntegracaoRecursoService.call(this);
    this.configuracao = settings.get('fikon.app');
    this.configEvents = classDefManager.getViewDef(-1896944810 /* Integração App Innovaro */);
    this.cupomPromocaoService = new CupomPromocaoService();
    this._documentStore = new DocumentStore();

}
inherits(FikonRecursosService, IntegracaoRecursoService);
FikonRecursosService.prototype._operacaoSimulacaoCustos = null;

/**
 * Tradutor de Alta Performance: Converte um array de nomes (Strings) em um array de chaves (IDs).
 * Utiliza as tabelas em cache (RAM) do ERP para realizar buscas O(1) sem onerar o Banco de Dados.
 *
 * @param {Array} nomes - Array de strings com os nomes (Ex: ["BRANCO", "AZUL"]).
 * @param {number} classKey - Chave da classe (Tabela) a ser pesquisada (Ex: Cores, Marcas).
 * @returns {Array} Array numérico com as chaves encontradas.
 * @private
 */
FikonRecursosService.prototype._traduzirNomesParaChaves = function (nomes, classKey) {
    if (!nomes || !Array.isArray(nomes) || nomes.length === 0) return [];

    var dsCache = classes.getCachedDataSet(classKey);
    var bkpIndex = dsCache.indexFieldNames;
    var bkpBookmark = dsCache.bookmark;
    var chavesEncontradas = [];

    try {
        dsCache.indexFieldNames = "NOME";

        for (var i = 0; i < nomes.length; i++) {
            var nomePesquisa = String(nomes[i]).trim().toUpperCase();
            if (dsCache.find(nomePesquisa)) {
                chavesEncontradas.push(dsCache.num('CHAVE'));
            } else {
                if (dsCache.fieldDefs.has("APELIDO")) {
                    dsCache.indexFieldNames = "APELIDO";
                    nomePesquisa = String(nomes[i]).trim().toUpperCase();
                    if (dsCache.find(nomePesquisa)) {
                        chavesEncontradas.push(dsCache.num('CHAVE'));
                    }
                }
            }
        }
    } finally {
        dsCache.bookmark = bkpBookmark;
        dsCache.indexFieldNames = bkpIndex;
    }

    return chavesEncontradas;
};

/**
 * Resolve a chave de um registro de lookup a partir do valor informado.
 * Aceita chave numérica, código ou nome; a validação de inexistência pode ser desabilitada.
 * @param {string} campo Nome do campo lookup na classe base.
 * @param {string|number} valor Chave, código ou nome do registro.
 * @param {boolean} [naoValidarInexistencia] Se verdadeiro, retorna null quando não localizar o registro.
 * @returns {number|null} Chave do registro encontrado.
 * @throws {Error} Se o campo não for lookup ou o valor não estiver cadastrado e a ausência for validada.
 */
FikonRecursosService.prototype.pegarChaveRegistro = function (campo, valor, naoValidarInexistencia) {
    var chave = null;

    if (valor) {
        var prop = campo + "_" + valor;

        if (!this._cacheChaves[prop]) {
            var campoXClass = this.instanciaClasseBase.fields.field(campo);

            if (campoXClass.type != "integer" || !campoXClass.classKey || campoXClass.lookupType != LookupType.RECORD) {
                throw new Error("O campo '" + campo + "' não é um lookup!");
            }

            if (!this._dadaSetsCacheLocal[campoXClass.classKey]) {
                this._dadaSetsCacheLocal[campoXClass.classKey] = classes.getCachedDataSet(campoXClass.classKey);
            }

            var dsCache = this._dadaSetsCacheLocal[campoXClass.classKey];

            var bkpIndex = dsCache.indexFieldNames;
            var bkpBookmark = dsCache.bookmark;

            try {
                if (isNumber(valor) && dsCache.findKey(Number(valor))) {
                    this._cacheChaves[prop] = dsCache.chave;
                } else {
                    dsCache.indexFieldNames = "CODIGO";
                    if (dsCache.find(valor)) {
                        this._cacheChaves[prop] = dsCache.chave;
                    } else {
                        dsCache.indexFieldNames = "NOME";
                        if (dsCache.find(valor)) {
                            this._cacheChaves[prop] = dsCache.chave;
                        }
                    }
                }
            } finally {
                dsCache.indexFieldNames = bkpIndex;
                dsCache.bookmark = bkpBookmark;
            }
        }

        chave = this._cacheChaves[prop];

        if (!chave && !naoValidarInexistencia) {
            throw new Error(this._pegarLabel(campoXClass) + " '" + valor + "' não está cadastrado(a) no sistema!");
        }
    }

    return chave;
};

/**
 * Busca recursos pelo(s) código(s) pesquisando de forma performática no DataSet de cache do ERP.
 * Instancia uma nova estrutura transacional e preenche apenas com os registros localizados.
 * @param {string|number|string[]|number[]} codigos - Código único ou array de códigos a serem pesquisados.
 * @returns {DataSet} DataSet em memória preenchido com as colunas CHAVE, CODIGO, NOME e CLASSE dos recursos.
 * @throws {Error} Lança exceção se o array de códigos for inválido ou vazio.
 * @private
 */
FikonRecursosService.prototype._obterRecursoPorCodigo = function (codigos) {
    var arrayCodigos = Array.isArray(codigos) ? codigos.slice() : [codigos];
    if (!arrayCodigos || arrayCodigos.length === 0) {
        throw new Error("Nenhum código informado para a busca.");
    }

    var recursosCache = classes.getCachedDataSet(-1897050565 /* Materiais e Produtos */);
    recursosCache.indexFieldNames = "CODIGO";

    var dsRecursos = new DataSet();
    dsRecursos.fieldDefs.add([
        { name: 'CHAVE', type: 'int64' }
    ]);
    dsRecursos.create();

    var bkpInsertWithKey = dsRecursos.insertWithKey;
    dsRecursos.insertWithKey = false;

    try {
        for (var i = 0; i < arrayCodigos.length; i++) {
            var codigoAtual = String(arrayCodigos[i]);
            if (!codigoAtual) {
                continue;
            }
            if (recursosCache.find(codigoAtual)) {
                dsRecursos.append();
                dsRecursos.chave = recursosCache.num('CHAVE');
                dsRecursos.post();
            }
        }
    } finally {
        dsRecursos.insertWithKey = bkpInsertWithKey;
    }

    dsRecursos.first();
    return dsRecursos;
};

/**
 * Prepara o estado interno da engine nativa de preços com os dados do momento (data/hora)
 * e o contexto operacional (venda, consumidor final, produto alvo) antes de invocar a consulta.
 * @param {number} recursoChave - Chave física do recurso.
 * @param {number} recursoClasse - Classe a qual o recurso pertence.
 * @param {number} [estabelecimento] - Chave opcional do estabelecimento que baliza a regra de negócio.
 * @private
 */
FikonRecursosService.prototype._prepararEngineDePreco = function (recursoChave, recursoClasse, estabelecimento) {
    var data = dbCache.dbDate;
    var hora = data.toString("hh:nn:ss");

    this._preco.validaRecursoSemFator = false;
    this._preco.filtro.inicio = data;
    this._preco.filtro.fim = data;
    this._preco.filtro.inicioh = hora;
    this._preco.filtro.fimh = hora;

    this._preco.filtro.classeoperacao = -1899999812 /* Vendas */;
    this._preco.filtro.pessoa = -1899931617 /* Consumidor Final - Consumidor Final */;
    this._preco.filtro.recursoorig = Number(recursoChave);
    this._preco.filtro.classerecurso = Number(recursoClasse);
    this._preco.filtro.estabelecimento = estabelecimento ? Number(estabelecimento) : null;
    this._preco.filtro.ufestabelecimento = estabelecimento.uf;
    this._preco.filtro.classeestabelec = estabelecimento.classe;
};

/**
 * Consulta a engine nativa de estoque do ERP.
 * Lê dinamicamente as parametrizações enviadas pelo Front-End (Opções).
 * @param {Object} opcoes - Contrato de requisição do Front-End.
 * @returns {DataSet} DataSet transacional com os saldos apurados.
 * @private
 */
FikonRecursosService.prototype._obtemSaldoRecurso = function (opcoes) {
    if (!opcoes.estabelecimento || !opcoes.recursos) {
        throw new Error("Os parâmetros 'estabelecimento' e 'recursos' são obrigatórios");
    }
    var consulta = new ConsultaSaldoDeRecurso();
    var tipoSaldo = TipoDeSaldoDeRecurso.COM_SALDO_POSITIVO_DE_QUANTIDADE_E_SALDO_QUALQUER_DE_CUSTO;
    if (opcoes.tipoSaldo === 2) {
        tipoSaldo = TipoDeSaldoDeRecurso.COM_SALDO_QUALQUER_DE_QUANTIDADE_E_SALDO_QUALQUER_DE_CUSTO;
    }

    consulta.tipoDeSaldo = tipoSaldo;
    consulta.movimentacBase = dbCache.dbDate;
    consulta.recursos = opcoes.recursos;
    consulta.estabelecimentos = opcoes.estabelecimento ? String(opcoes.estabelecimento) : "";
    consulta.agrupadoPorEstabelecimento = true;
    consulta.agrupadoPorRecurso = true;
    consulta.agrupadoPorLote = true;
    consulta.agrupadoPorDeposito = true;
    consulta.agrupadoPorLocalDeEscrituracao = false;
    consulta.trazIntencoesEntrada = false;
    consulta.agrupadoPorEtapa = false;
    consulta.trazApenasRecursosComPontaDeEstoque = opcoes.pontaEstoque || false;
    var saldo = consulta.saldo();

    return saldo;
};

/**
 * Consulta a engine nativa de preços do ERP para identificar regras de precificação vigentes (De/Por).
 * @param {number} recursoChave - A chave identificadora do recurso no banco de dados.
 * @param {number} recursoClasse - A classe a qual o recurso pertence.
 * @param {number} estabelecimento - A chave do estabelecimento (loja/filial) da operação de venda.
 * @param {number} [tabelaFallback] - Opcional. Tabela de preços base a ser utilizada como fallback.
 * @returns {{precoRegular: number|null, precoPromocional: number|null, vigencia: string, nomePromocao: string}}
 * @private
 */
FikonRecursosService.prototype._pegaEstatisticasDePreco = function (recursoChave, recursoClasse, estabelecimento, tabelaFallback) {
    var estatisticas = {
        precoRegular: null,
        precoPromocional: null,
        vigencia: "",
        nomePromocao: ""
    };

    try {
        this._prepararEngineDePreco(recursoChave, recursoClasse, estabelecimento);
        this._preco.tabelaFator = null;

        var resultadoPrincipal = this._preco.consulta();

        if (resultadoPrincipal && resultadoPrincipal.chave) {
            var fatorAtual = resultadoPrincipal.chave;
            var classeDoPreco = fatorAtual.classe;

            // Se o preço encontrado for PROMOCIONAL
            if (classes.isChildOf(classeDoPreco, -1894333856 /* Promocional */)) {
                estatisticas.precoPromocional = fatorAtual.fator;
                estatisticas.vigencia = fatorAtual.fim ? fatorAtual.fim.toString("YYYY-MM-DD") : "";
                estatisticas.nomePromocao = fatorAtual.tabfator ? fatorAtual.classe.nome : "";

                // Tenta achar o preço anterior nativo
                if (fatorAtual.fatoranterior && fatorAtual.fatoranterior > fatorAtual.fator) {
                    estatisticas.precoRegular = fatorAtual.fatoranterior;
                } else if (tabelaFallback) {
                    this._preco.tabelaFator = tabelaFallback;
                    var resultadoNormal = this._preco.consulta();
                    if (resultadoNormal && resultadoNormal.chave) {
                        estatisticas.precoRegular = resultadoNormal.chave.fator;
                    }
                }

                // TRAVA DE SEGURANÇA: Se tudo falhar, o preço regular é igual ao promocional.
                if (!estatisticas.precoRegular) {
                    estatisticas.precoRegular = estatisticas.precoPromocional;
                }

            } else {
                // Se o preço não for promocional, ele é o preço regular
                estatisticas.precoRegular = fatorAtual.fator;
            }
        }
    } catch (e) {
        log.write("Erro ao buscar preço na Engine de Promoção: " + e.message);
    }

    return estatisticas;
};

/**
 * Função Auxiliar (DAO): Processa o array de códigos alternativos do front-end.
 * Otimizado com carregamento em lote (Batch Preloading) para prevenir queries N+1.
 * O método NÃO executa applyUpdates para manter a integridade da transação pai.
 * @param {number} recursoChave Chave primária do recurso pai (MAE).
 * @param {Array} codigosApp Array de objetos vindo do Front-End: [{ tipo: "Gtin 13", codigo: 123456 }]
 * @returns {DataSet|null} DataSet da tabela CODIGO pronto para applyUpdates, ou nulo se não houver códigos.
 * @private
 */
FikonRecursosService.prototype._processarCodigosAdicionais = function (recursoChave, codigosApp) {
    if (!codigosApp || !Array.isArray(codigosApp) || codigosApp.length === 0) {
        return null;
    }

    var nomesTiposUnicos = [];
    for (var k = 0; k < codigosApp.length; k++) {
        if (codigosApp[k] && codigosApp[k].tipo) {
            var strTipo = String(codigosApp[k].tipo).trim().toUpperCase();
            if (nomesTiposUnicos.indexOf(strTipo) === -1) {
                nomesTiposUnicos.push(toSqlString(strTipo));
            }
        }
    }

    var mapaClasses = {};
    if (nomesTiposUnicos.length > 0) {
        var sqlClasses = "SELECT CHAVE, UPPER(NOME) AS NOME_UPPER FROM CLASSE WHERE UPPER(NOME) IN (" + nomesTiposUnicos.join(",") + ")";
        var dsClasses = database.query(sqlClasses);

        while (!dsClasses.eof) {
            mapaClasses[dsClasses.str('NOME_UPPER')] = dsClasses.num('CHAVE');
            dsClasses.next();
        }
    }
    var codigoExiste = classes.getCachedDataSet(-1897047986 /* Codigos de Recurso*/);
    codigoExiste.indexFieldNames = "MAE;CODIGO";

    var dsCodigo = dbCache.newTableStructure("CODIGO");
    dsCodigo.insertWithKey = true;


    for (var i = 0; i < codigosApp.length; i++) {
        var item = codigosApp[i];
        var chaveFornecedor = this._procurarFabricante(item.fornecedor);
        if (!item.tipo || !item.codigo) {
            throw new Error("Cada objeto dentro da lista 'codigos' deve conter as propriedades 'tipo' e 'codigo'.");
        }
        if (!codigoExiste.find([recursoChave, String(item.codigo)])) {
            var tipoNormalizado = String(item.tipo).trim().toUpperCase();
            var chaveClasseAssociada = mapaClasses[tipoNormalizado];

            if (!chaveClasseAssociada) {
                throw new Error("O tipo de código '" + item.tipo + "' não existe na base de dados. Verifique a grafia.");
            }
            dsCodigo.append();
            dsCodigo.mae = recursoChave;
            dsCodigo.classe = chaveClasseAssociada;
            dsCodigo.codigo = String(item.codigo);
            dsCodigo.fornecedor = chaveFornecedor;
            dsCodigo.post();
        }
    }

    return dsCodigo;
};

/**
 * Processa uma lista de fornecedores vinculando-os a uma chave de recurso.
 * Verifica a existência de cada fornecedor e realiza a inserção ou atualização (upsert)
 * dos dados na tabela correspondente.
 * * @private
 * @param {string|number} recursoChave - A chave identificadora do recurso ao qual os fornecedores serão vinculados.
 * @param {Array<Object>} fornecedores - Lista de objetos contendo os dados dos fornecedores a serem processados.
 * @param {string} fornecedores[].fornecedor - O nome ou identificador do fornecedor para busca na base.
 * @param {string} [fornecedores[].principal] - Flag indicando se é o fornecedor principal ('S' para sim).
 * @param {number|string} [fornecedores[].entrega] - Quantidade de dias previstos para entrega.
 * @param {number|string} [fornecedores[].logistica] - Quantidade de dias previstos para logística.
 * * @returns {Object|null} Retorna o dataset contendo os registros processados (editados ou recém-criados), 
 * ou `null` caso a lista de fornecedores seja inválida ou vazia.
 * * @throws {Error} Lança um erro se o nome do fornecedor passado no array não for encontrado na base de dados.
 */
FikonRecursosService.prototype._processarFornecedores = function (recursoChave, fornecedores) {
    if (!fornecedores || !Array.isArray(fornecedores) || fornecedores.length === 0) {
        return null;
    }
    var classePadrao = -1897054194; /* Recursos por Fornecedor */
    var dsFornecedorEdit = classes.getCachedDataSet(classePadrao);
    dsFornecedorEdit.indexFieldNames = 'RECURSO;FORNECEDOR';
    dsFornecedorEdit.automaticApplyUpdates = false;

    try {
        for (var i = 0; i < fornecedores.length; i++) {
            var item = fornecedores[i];

            var chaveFornecedor = this._procurarFabricante(item.fornecedor);
            if (!chaveFornecedor) {
                throw new Error("O Fornecedor '" + item.fornecedor + "' não existe na base de dados. Verifique a grafia.");
            }

            if (dsFornecedorEdit.find([recursoChave, chaveFornecedor])) {
                dsFornecedorEdit.edit();
                dsFornecedorEdit.recurso = recursoChave;
                dsFornecedorEdit.classe = classePadrao; /* Fornecedores */
                dsFornecedorEdit.fornecedor = chaveFornecedor;
                dsFornecedorEdit.fornecprincipal = item.principal === 'S' ? 'T' : '';
                dsFornecedorEdit.diasentrega = Number(item.entrega || 0);
                dsFornecedorEdit.diaslogistica = Number(item.logistica || 0);
                dsFornecedorEdit.diasressup = Number(item.entrega || 0) + Number(item.logistica || 0);
                dsFornecedorEdit.post();
            } else {
                dsFornecedorEdit.append();
                dsFornecedorEdit.recurso = recursoChave;
                dsFornecedorEdit.classe = classePadrao;
                dsFornecedorEdit.fornecedor = chaveFornecedor;
                dsFornecedorEdit.fornecprincipal = item.principal === 'S' ? 'T' : '';
                dsFornecedorEdit.diasentrega = Number(item.entrega || 0);
                dsFornecedorEdit.diaslogistica = Number(item.logistica || 0);
                dsFornecedorEdit.diasressup = Number(item.entrega || 0) + Number(item.logistica || 0);
                dsFornecedorEdit.post();
            }
        }
    } catch (e) {
        throw new Error(e.message);
    }

    return dsFornecedorEdit;
};

/**
 * Processa fatores de conversão de unidades de medida de um recurso.
 * Atualiza vínculos existentes e prepara novos vínculos para gravação.
 * @param {number} recursoChave Chave do recurso associado aos fatores.
 * @param {Array<Object>} fatores Fatores com unidade, valor e indicação de unidade principal.
 * @returns {DataSet|null} DataSet com os vínculos alterados ou criados; null se a lista estiver vazia.
 * @throws {Error} Quando alguma unidade informada não estiver cadastrada.
 * @private
 */
FikonRecursosService.prototype._processarFatores = function (recursoChave, fatores) {
    if (!fatores || !Array.isArray(fatores) || fatores.length === 0) {
        return null;
    }

    var classePadrao = -1896983020; /* Vínculos entre Recursos e Unidades de Medidas */

    var sql = "SELECT CHAVE, RECURSO, CLASSE, VALOR, UNIDMEDIDA, UNIDPADRAO, VERSAO " +
        "FROM VINCULA WHERE RECURSO = " + toSqlString(recursoChave);

    var dsFatoresTransacao = database.query(sql);
    dsFatoresTransacao.insertWithKey = true;

    for (var i = 0; i < fatores.length; i++) {
        var item = fatores[i];

        var dsUnidMedida = this._unidesDeMedida;
        dsUnidMedida.indexFieldNames = "CODIGO";

        var chaveUnidade;
        if (dsUnidMedida.find(item.unidade)) {
            chaveUnidade = dsUnidMedida.num('CHAVE');
        } else {
            throw new Error("A Unidade de Medida '" + item.unidade + "' não existe na base de dados do sistema. Verifique a grafia.");
        }

        var fatorEncontrado = false;
        for (dsFatoresTransacao.first(); !dsFatoresTransacao.eof; dsFatoresTransacao.next()) {
            if (dsFatoresTransacao.num('UNIDMEDIDA') === chaveUnidade) {
                fatorEncontrado = true;
                break;
            }
        }

        if (fatorEncontrado) {
            dsFatoresTransacao.edit();
            dsFatoresTransacao.valor = item.valor;
            dsFatoresTransacao.unidpadrao = item.principal === 'S' ? 'T' : '';
            dsFatoresTransacao.post();
        } else {
            dsFatoresTransacao.append();
            dsFatoresTransacao.recurso = recursoChave;
            dsFatoresTransacao.classe = classePadrao;
            dsFatoresTransacao.valor = item.valor;
            dsFatoresTransacao.unidmedida = chaveUnidade;
            dsFatoresTransacao.unidpadrao = item.principal === 'S' ? 'T' : '';
            dsFatoresTransacao.post();
        }
    }

    return dsFatoresTransacao;
};


/**
 * Consulta a engine nativa do ERP para recuperar o preço unitário vigente imediato.
 * Diferencia-se de `_pegaEstatisticasDePreco` por ser de resposta leve `O(1)`.
 * @param {number} recursoChave - A chave identificadora do recurso.
 * @param {number} recursoClasse - A classe identificadora do recurso.
 * @param {number} estabelecimento - O estabelecimento no qual se dará a operação.
 * @returns {{precoVigente: number, precoSecundario: number|null, tabelaChave: number|null, tabelaSecundariaChave: number|null, isPromocional: boolean}}
 * @private
 */
FikonRecursosService.prototype._pegaPrecoVigente = function (recursoChave, recursoClasse, estabelecimento) {
    var resultadoPreco = {
        precoVigente: 0,
        precoSecundario: null,
        tabelaChave: null,
        tabelaSecundariaChave: null,
        isPromocional: false
    };

    try {
        this._prepararEngineDePreco(recursoChave, recursoClasse, estabelecimento);
        this._preco.tabelaFator = null;

        var resultado = this._preco.consulta();

        if (resultado && resultado.chave) {
            var fatorAtual = resultado.chave;
            resultadoPreco.precoVigente = fatorAtual.fator;
            resultadoPreco.tabelaChave = fatorAtual.tabfator;
            resultadoPreco.isPromocional = classes.isChildOf(fatorAtual.classe, -1894333856 /* Promocional */);

            var modoObtencaoPreco = Number(settings.get('inn.store.comportamento.modoObtencaoPrecoUnitario'));
            var habilitaPrecoSecundario =
                modoObtencaoPreco === StoreStatus.ModoObtencaoPreco.A_VISTA ||
                modoObtencaoPreco === StoreStatus.ModoObtencaoPreco.A_PRAZO;
            var tabelaCondicao = fatorAtual.tabfator ? fatorAtual.tabfator.tabelacondicao : null;

            if (habilitaPrecoSecundario && tabelaCondicao) {
                this._preco.tabelaFator = tabelaCondicao;
                var resultadoSecundario = this._preco.consulta();
                if (resultadoSecundario && resultadoSecundario.chave && resultadoSecundario.chave.fator > 0) {
                    resultadoPreco.precoSecundario = resultadoSecundario.chave.fator;
                    resultadoPreco.tabelaSecundariaChave = tabelaCondicao;
                }
            }
        }
    } catch (e) {
        log.write("Erro ao buscar preco vigente na Engine: " + e.message);
    } finally {
        this._preco.tabelaFator = null;
    }

    return resultadoPreco;
};

/**
    * Método auxiliar para procurar ou criar um registro de atributo (cor, tamanho, modelo) na tabela de atributos genérica.
    * O método é idempotente e seguro para concorrência, utilizando o cache para minimizar queries e somente inserindo se necessário.
    * @param {string|number} valor - O valor do atributo a ser procurado ou criado.
    * @param {number} classeAtributo - A classe do atributo (ex: -1898190379 para cor, -1897052082 para tamanho).
    * @return {number|null} Retorna a chave do atributo encontrado ou criado, ou null se o valor for inválido.
    * @throws {Error} Lança exceção se houver falha na criação do atributo ou inconsistência de dados.
 */
FikonRecursosService.prototype._procurarOuCriarAtributoTabela = function (valor, classeAtributo, dsAtributos) {
    if (!valor) return null;

    var valorStr = String(valor).trim().toUpperCase();
    var dsCache = classes.getCachedDataSet(classeAtributo);

    var bkpBookmark = dsCache.bookmark;
    var bkpIndex = dsCache.indexFieldNames;

    try {
        dsCache.indexFieldNames = "NOME";
        if (dsCache.find(valorStr)) {
            return dsCache.num('CHAVE');
        }
    } finally {
        dsCache.bookmark = bkpBookmark;
        dsCache.indexFieldNames = bkpIndex;
    }
    if (!dsAtributos) {
        throw new Error(
            "DataSet de atributos não informado para criação do atributo '" +
            valorStr +
            "'."
        );
    }

    dsAtributos.insertWithKey = true;
    dsAtributos.append();
    dsAtributos.classe = classeAtributo;
    dsAtributos.codigo = valorStr.substring(0, 50);
    dsAtributos.nome = valorStr;
    dsAtributos.post();

    return dsAtributos.chave;
};

/**
    * Método auxiliar para procurar a classe de recurso com base em um valor que pode ser chave ou nome.
    * O método é flexível para aceitar tanto a chave numérica quanto o nome da classe, e valida se a classe pertence à hierarquia correta.
    * @param {string|number} valor - O valor da classe a ser procurada, pode ser chave ou nome.
    * @return {number|null} Retorna a chave da classe encontrada, ou null se o valor for inválido ou não encontrado.
    * @throws {Error} Lança exceção se a classe não for encontrada ou se a classe encontrada não pertencer à hierarquia de Materiais e Produtos.
*/
FikonRecursosService.prototype._procurarClasseRecurso = function (valor) {
    if (!valor) return null;

    var chaveClasse = null;
    var isNumero = (typeof valor === 'number' || !isNaN(Number(valor)));

    if (isNumero) {
        var chaveExisteCacheLocal = dbCache.findKey(valor);
        var tabelaChave = chaveExisteCacheLocal ? chaveExisteCacheLocal.tableName.toUpperCase() : null;
        if (chaveExisteCacheLocal && tabelaChave == "CLASSE") {
            chaveClasse = Number(valor);
        }

    } else {
        const tabelaClasse = new DataSet();
        tabelaClasse.fieldDefs.add([
            { name: 'CHAVE', type: 'int64' },
            { name: 'NOME', type: 'string', size: 150 }
        ]);
        tabelaClasse.create();
        tabelaClasse.logChanges = false;

        const classesProdutos = classes.getChildren(-1897050565 /* Materiais e Produtos */).split(',');
        for (let index = 0; index < classesProdutos.length; index++) {
            const classe = Number(classesProdutos[index]);
            tabelaClasse.append();
            tabelaClasse.chave = classe;
            tabelaClasse.nome = classe.nome.toUpperCase();
            tabelaClasse.post();
        }
        tabelaClasse.indexFieldNames = 'NOME';
        if (!tabelaClasse.find(valor.toUpperCase())) {
            throw new Error("A classe de recurso '" + valor + "' não foi encontrada na base de dados.");
        }
        chaveClasse = tabelaClasse.num('CHAVE');

    }

    if (!classes.isChildOf(chaveClasse, -1897050565 /* Materiais e Produtos */)) {
        throw new Error("A classe '" + valor + "' não é válida pois não pertence à hierarquia de Materiais e Produtos.");
    }

    return chaveClasse;
};

/**
    * Método auxiliar para procurar um fabricante pelo código ou nome, utilizando o cache para performance.
    * O método é flexível para aceitar tanto a chave numérica quanto o nome do fabricante, e lança uma exceção amigável se não encontrado.
    * @param {string|number} valor - O valor do fabricante a ser procurado, pode ser chave ou nome.
    * @return {number|null} Retorna a chave do fabricante encontrado, ou null se o valor for inválido.
    * @throws {Error} Lança exceção se o fabricante não for encontrado, com mensagem orientando a cadastrar o fabricante no sistema.
    * 
*/

FikonRecursosService.prototype._procurarFabricante = function (valor) {
    if (!valor) return null;

    var dsCache = classes.getCachedDataSet(-2007888000 /* Fornecedores */);
    var bkpBookmark = dsCache.bookmark;
    var bkpIndex = dsCache.indexFieldNames;

    try {
        var isNumero = (typeof valor === 'number' || !isNaN(Number(valor)));

        if (isNumero && dsCache.findKey(Number(valor))) {
            return dsCache.num('CHAVE');
        }

        if (isNumero) {
            dsCache.indexFieldNames = "CODIGO";
            if (dsCache.find(Number(valor))) {
                return dsCache.num('CHAVE');
            }
        }

        dsCache.indexFieldNames = "NOME";
        var valorStr = String(valor).trim().toUpperCase();
        if (dsCache.find(valorStr)) {
            return dsCache.num('CHAVE');
        }

    } finally {
        dsCache.bookmark = bkpBookmark;
        dsCache.indexFieldNames = bkpIndex;
    }

    throw new Error("Fabricante '" + valor + "' não encontrado na base de dados. Cadastre este fabricante no sistema antes de utilizá-lo.");
};

/**
 * Lista as classes de recurso disponíveis na hierarquia de Materiais e Produtos, retornando um array de objetos com chave, nome e chave/nome da classe mãe.
 * @returns {Array} Array de objetos representando as classes de recurso, com as propriedades: chave, nome, chaveMae, nomeClasseMae.
 * @throws {Error} Lança exceção se houver falha ao acessar as classes ou se a hierarquia estiver inconsistente.
 */
FikonRecursosService.prototype.listarClassesDeRecurso = function () {
    var retorno = [];
    var classePai = -1897050565; /* Materiais e Produtos */
    var classeRecursos = classes.getChildren(classePai).split(",");

    for (var i = 0; i < classeRecursos.length; i++) {
        if (!classeRecursos[i]) continue;
        var classeChave = Number(classeRecursos[i]);
        var chaveClasseMae = DBKey.from(classeChave).num('MAE');
        var nomeClasseMae = DBKey.from(chaveClasseMae).str('NOME');
        var nomeClasse = DBKey.from(classeChave).str('NOME');
        retorno.push({
            chave: classeChave,
            chaveMae: chaveClasseMae,
            nome: nomeClasse,
            nomeClasseMae: nomeClasseMae
        });
    }
    return retorno;
};

/**
 * Lista as unidades de medida cadastradas no sistema, retornando um array de objetos com chave, código e nome.
 * @returns {Array} Array de objetos representando as unidades de medida, com as propriedades: chave, codigo, nome.
 * @throws {Error} Lança exceção se houver falha ao acessar o cache de unidades de medida ou se o cache estiver vazio.
 */
FikonRecursosService.prototype.listarUnidadesDeMedida = function () {
    var retorno = [];
    var ds = this._unidesDeMedida;
    var bkp = ds.bookmark;
    try {
        for (ds.first(); !ds.eof; ds.next()) {
            retorno.push({
                chave: ds.num('CHAVE'),
                codigo: ds.str('CODIGO'),
                nome: ds.str('NOME')
            });
        }
    } finally {
        ds.bookmark = bkp;
    }
    return retorno;
};

/**
 * Lista as marcas cadastradas no sistema, retornando um array de objetos com chave, código e nome.
 * @returns {Array} Array de objetos representando as marcas, com as propriedades: chave, codigo, nome.
 * @throws {Error} Lança exceção se houver falha ao acessar o cache de marcas ou se o cache estiver vazio.
 */
FikonRecursosService.prototype.listarMarcas = function () {
    var retorno = [];
    var ds = this._marcas;
    var bkp = ds.bookmark;
    try {
        for (ds.first(); !ds.eof; ds.next()) {
            retorno.push({
                chave: ds.num('CHAVE'),
                codigo: ds.str('CODIGO'),
                nome: ds.str('NOME')
            });
        }
    } finally {
        ds.bookmark = bkp;
    }
    return retorno;
};

/**
 * Lista as classificações fiscais cadastradas no sistema, retornando um array de objetos com chave, código e nome.
 * @returns {Array} Array de objetos representando as classificações fiscais, com as propriedades: chave, codigo, nome.
 * @throws {Error} Lança exceção se houver falha ao acessar o cache de classificações fiscais ou se o cache estiver vazio.
 */
FikonRecursosService.prototype.listarClassificacoesFiscais = function () {
    var retorno = [];
    var ds = this._classificoesFiscais;
    var bkp = ds.bookmark;
    try {
        for (ds.first(); !ds.eof; ds.next()) {
            retorno.push({
                chave: ds.num('CHAVE'),
                codigo: ds.str('CODIGO'),
                nome: ds.str('NOME')
            });
        }
    } finally {
        ds.bookmark = bkp;
    }
    return retorno;
};

/**
 * Lista as procedências cadastradas no sistema, retornando um array de objetos com chave, código e nome.
 * @returns {Array} Array de objetos representando as procedências, com as propriedades: chave, codigo, nome.
 * @throws {Error} Lança exceção se houver falha ao acessar o cache de procedências ou se o cache estiver vazio.
 */
FikonRecursosService.prototype.listarProcedencias = function () {
    var retorno = [];
    var ds = this._procedencias;
    var bkp = ds.bookmark;
    try {
        for (ds.first(); !ds.eof; ds.next()) {
            retorno.push({
                chave: ds.num('CHAVE'),
                codigo: ds.str('CODIGO'),
                nome: ds.str('NOME')
            });
        }
    } finally {
        ds.bookmark = bkp;
    }
    return retorno;
};

/**
 * Processa a consulta de promoções para um conjunto de códigos de recurso, retornando um objeto com o desconto total e os detalhes de cada produto.
 * O método é otimizado para evitar consultas N+1, utilizando caching interno para preços e recursos, e realizando os cálculos de desconto de forma eficiente.
 * @param {Array} dadosDoApp - Array de objetos representando os itens do aplicativo, com as propriedades: posicaoItem, codigo, estabelecimento, tabelaPreco.
 * @return {Object} Retorna um objeto com as propriedades: codigoPromocao, descontoValorTotal, esgotado, mensagemPromocional, produtos (array de detalhes de cada produto), quantidadeDisponivel.
 * @throws {Error} Lança exceção se os dados do aplicativo forem inválidos ou se houver falha ao consultar os recursos ou preços.
 */
FikonRecursosService.prototype.consultaPromocao = function (dadosDoApp) {
    var mapaCodigos = {};
    var arrayCodigosLimpos = [];

    for (var i = 0; i < dadosDoApp.length; i++) {
        var codigoAtual = String(dadosDoApp[i].codigo);
        if (!mapaCodigos[codigoAtual]) {
            mapaCodigos[codigoAtual] = true;
            arrayCodigosLimpos.push(codigoAtual);
        }
    }

    var dsRecursos = this._obterRecursoPorCodigo(arrayCodigosLimpos);
    var mapaRecursos = {};

    for (dsRecursos.first(); !dsRecursos.eof; dsRecursos.next()) {
        mapaRecursos[dsRecursos.str('CHAVE.CODIGO')] = {
            chave: dsRecursos.num('CHAVE'),
            classe: dsRecursos.num('CHAVE.CLASSE')
        };
    }

    var mapaPrecos = {};
    var valorTotalDesconto = 0;
    var listaProdutosRetorno = [];

    for (var j = 0; j < dadosDoApp.length; j++) {
        var itemApp = dadosDoApp[j];
        var codigoApp = String(itemApp.codigo);
        var estabelecimentoApp = itemApp.estabelecimento;

        var tabelaFallbackApp = itemApp.tabelaPreco || this.configuracao.tabelaPadrao;

        var valorDescontoItem = 0;
        var precoAnterior = 0;
        var precoAtual = 0;
        var vigencia = "";
        var nomePromocao = "";

        var dadosRecurso = mapaRecursos[codigoApp];
        if (!dadosRecurso) {
            throw new Error("Recurso com código '" + codigoApp + "' não encontrado na base de dados.");
        }

        if (dadosRecurso && estabelecimentoApp) {
            var chaveCachePreco = codigoApp + "_" + estabelecimentoApp + "_" + (tabelaFallbackApp || "def");

            if (!mapaPrecos[chaveCachePreco]) {
                mapaPrecos[chaveCachePreco] = this._pegaEstatisticasDePreco(
                    dadosRecurso.chave,
                    dadosRecurso.classe,
                    estabelecimentoApp,
                    tabelaFallbackApp
                );
            }

            var estatisticasPreco = mapaPrecos[chaveCachePreco];

            if (estatisticasPreco) {
                var pRegular = estatisticasPreco.precoRegular || 0;
                var pPromo = estatisticasPreco.precoPromocional;

                if (pPromo !== null) {
                    precoAtual = pPromo;

                    precoAnterior = (pRegular > pPromo) ? pRegular : pPromo;

                    valorDescontoItem = Number((precoAnterior - precoAtual).toFixed(2));
                    valorTotalDesconto += valorDescontoItem;

                    vigencia = estatisticasPreco.vigencia;
                    nomePromocao = estatisticasPreco.nomePromocao;
                } else {
                    precoAnterior = 0;
                    precoAtual = 0;
                    valorDescontoItem = 0;
                    vigencia = "";
                    nomePromocao = "";
                }
            }
        }

        listaProdutosRetorno.push({
            posicaoItem: itemApp.posicaoItem,
            codigo: codigoApp,
            precoAnterior: precoAnterior,
            precoAtual: precoAtual,
            desconto: valorDescontoItem,
            vigencia: vigencia,
            nomePromocao: nomePromocao
        });
    }

    return {
        codigoPromocao: "",
        descontoValorTotal: Number(valorTotalDesconto.toFixed(2)),
        esgotado: false,
        mensagemPromocional: "Consulta das promoções realizada com sucesso.",
        produtos: listaProdutosRetorno,
        quantidadeDisponivel: ""
    };
};

/**
 * Consulta os preços vigentes para um conjunto de códigos de recurso e estabelecimentos, retornando um array de objetos com os detalhes de cada produto.
 * O método é otimizado para evitar consultas N+1, utilizando caching interno para preços e recursos, e realizando as consultas de forma eficiente.
 * @param {Array} dadosDoApp - Array de objetos representando os itens do aplicativo, com as propriedades: codigo, estabelecimento.
 * @return {Object} Retorna um objeto com as propriedades: sucesso (boolean) e produtos (array de detalhes de cada produto, incluindo código, nome, recursoChave, estabelecimento, tabelaChave, precoVigente e isPromocional).
 * @throws {Error} Lança exceção se os dados do aplicativo forem inválidos ou se houver falha ao consultar os recursos ou preços.
 */
FikonRecursosService.prototype.consultaPreco = function (dadosDoApp) {
    var mapaCodigos = {};
    var arrayCodigosLimpos = [];

    for (var i = 0; i < dadosDoApp.length; i++) {
        var codigoAtual = String(dadosDoApp[i].codigo);
        if (!mapaCodigos[codigoAtual]) {
            mapaCodigos[codigoAtual] = true;
            arrayCodigosLimpos.push(codigoAtual);
        }
    }

    var dsRecursos = this._obterRecursoPorCodigo(arrayCodigosLimpos);
    var mapaRecursos = {};

    for (dsRecursos.first(); !dsRecursos.eof; dsRecursos.next()) {
        mapaRecursos[dsRecursos.str('CHAVE.CODIGO')] = {
            chave: dsRecursos.num('CHAVE'),
            classe: dsRecursos.num('CHAVE.CLASSE'),
            nome: dsRecursos.str('CHAVE.NOME')
        };
    }

    var mapaPrecos = {};
    var listaProdutosRetorno = [];

    for (var j = 0; j < dadosDoApp.length; j++) {
        var itemApp = dadosDoApp[j];
        var codigoApp = String(itemApp.codigo);
        var estabelecimentoApp = itemApp.estabelecimento;

        var estatisticasPreco = {
            precoVigente: 0,
            precoSecundario: null,
            tabelaChave: null,
            tabelaSecundariaChave: null,
            isPromocional: false
        };

        var dadosRecurso = mapaRecursos[codigoApp];

        if (!dadosRecurso) {
            throw new Error("Recurso com código '" + codigoApp + "' não encontrado na base de dados.");
        }

        if (dadosRecurso && estabelecimentoApp) {
            var chaveCachePreco = codigoApp + "_" + estabelecimentoApp;

            if (!mapaPrecos[chaveCachePreco]) {
                mapaPrecos[chaveCachePreco] = this._pegaPrecoVigente(
                    dadosRecurso.chave,
                    dadosRecurso.classe,
                    estabelecimentoApp
                );
            }
            estatisticasPreco = mapaPrecos[chaveCachePreco];
        }

        if (!estatisticasPreco.precoVigente && !this.configuracao.ignorarProdutoSemPreco) {
            throw new Error("Não foi encontrado preço vigente para o produto " + codigoApp + " neste estabelecimento.");
        }

        listaProdutosRetorno.push({
            codigo: codigoApp,
            nome: dadosRecurso.nome,
            recursoChave: dadosRecurso.chave,
            estabelecimento: estabelecimentoApp,
            tabelaChave: estatisticasPreco.tabelaChave,
            tabelaSecundariaChave: estatisticasPreco.tabelaSecundariaChave,
            precoVigente: estatisticasPreco.precoVigente,
            precoSecundario: estatisticasPreco.precoSecundario,
            isPromocional: estatisticasPreco.isPromocional
        });
    }

    return { sucesso: true, produtos: listaProdutosRetorno };
};

FikonRecursosService.prototype._obterChavePessoaPorCodigo = function (codigo) {
    var codigoBusca = (codigo === null || codigo === undefined) ? "" : String(codigo).trim();
    if (!codigoBusca) {
        throw new Error("Código da pessoa não informado.");
    }

    var dsPessoas = classes.getCachedDataSet(-2007890000 /* Pessoas */);
    var bkpIndex = dsPessoas.indexFieldNames;
    var bkpBookmark = dsPessoas.bookmark;
    var chave = null;

    try {
        dsPessoas.indexFieldNames = "CODIGO";
        if (dsPessoas.find(codigoBusca)) {
            chave = dsPessoas.num('CHAVE');
        }
    } finally {
        dsPessoas.indexFieldNames = bkpIndex;
        dsPessoas.bookmark = bkpBookmark;
    }

    if (!chave) {
        throw new Error("Pessoa com o código '" + codigoBusca + "' não está cadastrada no sistema!");
    }

    return chave;
};

/**
 * Consulta a validade e as regras de um cupom de desconto para um determinado cliente, estabelecimento e lista de itens.
 * O método avalia se o cupom está ativo, verifica as regras de uso (ex: valor mínimo) e calcula o desconto correspondente.
 * 
 * @param {Object} dados - Objeto contendo as informações necessárias para a validação do cupom.
 * @return {Object} Retorna um objeto com os detalhes da validação (ex: sucesso, isValido, valorDesconto, mensagem).
 * @throws {Error} Lança exceção se os dados fornecidos forem inválidos ou se houver falha na consulta.
 */
FikonRecursosService.prototype.consultarCupomDeDesconto = function (dados) {
    // Converte o código da pessoa recebido no payload na chave correspondente
    if (dados && dados.pessoa !== undefined && dados.pessoa !== null && String(dados.pessoa).trim() !== "") {
        dados.pessoa = this._obterChavePessoaPorCodigo(dados.pessoa);
    }

    // Verifica se existem itens para processar, evitando erros caso a lista venha vazia
    if (dados && dados.itens && dados.itens.length > 0) {

        for (var i = 0; i < dados.itens.length; i++) {
            // 1. Captura o código que veio no campo 'recurso'
            var codigoAtual = String(dados.itens[i].codigo);

            // 2. Passa o código pelo método de conversão
            // (Ajuste a chamada abaixo para o local onde seu método realmente está, ex: this.transformarCodigoEmChave)
            var dsRecursos = this._obterRecursoPorCodigo(codigoAtual);

            // 3. Substitui o valor no objeto original
            dados.itens[i].recurso = dsRecursos.num('CHAVE');
        }
    }

    try {
        var retorno = this.cupomPromocaoService.reserva(dados);
    } catch (e) {
        throw new Error("Erro ao consultar cupom de desconto:" + e.message);
    }

    return retorno;
};

/**
 * Confirma uma reserva de cupom de desconto.
 * @param {Object} dados Identificador e informações da reserva do cupom.
 * @returns {Object} Resultado retornado pelo serviço de promoção.
 * @throws {Error} Quando a reserva não é informada ou já foi confirmada.
 */
FikonRecursosService.prototype.confirmarCupomDeDesconto = function (dados) {
    var retorno;
    try {
        var idCupom = dados.identificadorReserva;

        if (!idCupom) {
            throw new Error("Identificador do cupom (crpedido) não informado.");
        }
        var sqlValidacao = "SELECT * FROM PROMOCAO WHERE CLASSE = -1896040707 AND crpedido IN (" + idCupom + ")";
        var dsClasse = database.query(sqlValidacao);
        if (!dsClasse.isEmpty) {
            throw new Error("Este cupom já possui confirmação.");
        }
        retorno = this.cupomPromocaoService.confirma(dados);

    } catch (e) {
        throw new Error("Erro ao confirmar cupom de desconto:" + e.message);
    }

    return retorno;
};

/**
 * Inicializa e configura a operação de pedido reutilizada pela simulação de custos.
 * @returns {void}
 * @private
 */
FikonRecursosService.prototype._inicializarOperacaoPedido = function () {
    if (!this.operacao) {
        this.operacao = new OperacaoPedido(
            -1899999817 /* Saídas */
        );

        this.operacao.usuario = session.getUserKey ? session.getUserKey() : session.userKey;

        this.operacao.bloqueiosQueNaoImpedemAGravacaoDaOperacao = [
            -1897048306
        ];

        this.operacao.applyUpdatesDosDataSetsNaGravacao = false;
        this.operacao.fechaOperacaoNoTerminoDaGravacao = false;
        this.operacao.habilitaCalculoTributario = true;
        this.operacao.habilitaValidacaoDePreco = false;
        this.operacao.habilitaCalculoDoCustoMedio = false;
    }
};

/**
 * Preenche o cabeçalho do pedido usado na simulação tributária.
 * @param {OperacaoPedido} operacao Operação que receberá o cabeçalho.
 * @param {number} estabelecimento Chave do estabelecimento da venda simulada.
 * @returns {void}
 * @private
 */
FikonRecursosService.prototype._preencherCabecalhoPedido = function (operacao, estabelecimento) {
    var pedidoCab = operacao.pedidoCab;
    pedidoCab.emissaomovh = dbCache.dbDate;
    pedidoCab.emissao = dbCache.dbDate;
    pedidoCab.estabeleci = estabelecimento;
    pedidoCab.estabeleciped = estabelecimento;
    pedidoCab.locescritu = DBKey.from(estabelecimento).num('LOCESCRITU');
    pedidoCab.pessoa = operacao.usuario.entidade;
    pedidoCab.post();
};

/**
 * Adiciona um item à operação simulada, obtendo as sugestões de classe, núcleo e preço.
 * @param {OperacaoPedido} operacao Operação que receberá o item.
 * @param {number} recursoChave Chave do recurso a simular.
 * @param {number} estabelecimento Chave do estabelecimento da venda simulada.
 * @returns {void}
 * @throws {Error} Quando não há sugestão de classe, núcleo ou preço para o recurso.
 * @private
 */
FikonRecursosService.prototype._preencherItensPedido = function (operacao, recursoChave, estabelecimento) {
    var pedidoCab = operacao.pedidoCab;
    var pedido = operacao.pedido;

    pedido.append();
    pedido.recurso = recursoChave;
    pedido.quantidade = 1;
    pedido.tiposaida = -1894743958;

    pedido.classe = SugestaoPedido.pegaSugestaoClasse(
        pedidoCab,
        pedido,
        [["classepedido", -1899999817]] /* Saídas */
    );
    if (!pedido.classe) {
        throw new Error("Não foi encontrada sugestão de classe para o recurso " + recursoChave + ".");
    }

    pedido.nucleo = SugestaoPedido.pegaSugestaoNucleo(
        pedidoCab,
        pedido,
        [["classepedido", -1899999817]] /* Saídas */
    );

    if (!pedido.nucleo) {
        throw new Error("Não foi encontrada sugestão de núcleo para o recurso " + recursoChave + ".");
    }

    var precoInfo = this._pegaPrecoVigente(
        recursoChave,
        DBKey.from(recursoChave).num('CLASSE'),
        estabelecimento
    );

    if (!precoInfo) {
        throw new Error("Produto sem preço no sistema!");
    }
    pedido.unitario = precoInfo.precoVigente;
    pedido.item = pedido.unitario * pedido.quantidade;
    pedido.locescritu = pedidoCab.locescritu;
    pedido.post();
};

/**
 * Simula uma venda de um recurso e retorna custo e percentuais tributários calculados pelo ERP.
 * @param {number} recursoChave Chave do recurso a simular.
 * @param {number} estabelecimento Chave do estabelecimento da venda.
 * @returns {{custo: number, icmsPerc: number, icmsRed: number, pisPerc: number, cofinsPerc: number}} Valores calculados; campos ausentes no pedido retornam zero.
 * @throws {Error} Quando a operação ou o cálculo tributário falhar.
 * @private
 */
FikonRecursosService.prototype._simularCustosETributos = function (recursoChave, estabelecimento) {
    var retorno = {
        custo: 0,
        icmsPerc: 0,
        icmsRed: 0,
        pisPerc: 0,
        cofinsPerc: 0
    };

    this._inicializarOperacaoPedido();

    var operacao = this.operacao;

    try {
        if (!operacao.aberta) {
            operacao.nova();
        }
        operacao.pedido.empty();
        this._preencherCabecalhoPedido(operacao, estabelecimento);
        this._preencherItensPedido(operacao, recursoChave, estabelecimento);

        operacao.calcula();

        var pedido = operacao.pedido;
        pedido.first();

        if (!pedido.eof) {
            var safeGet = function (fieldName) {
                return pedido.findField(fieldName) > -1
                    ? pedido.num(fieldName)
                    : 0;
            };

            retorno.custo = safeGet('CUSTOCONT');
            retorno.icmsPerc = safeGet('ICMSALIQ');
            retorno.icmsRed = safeGet('REDUBCICMSPERC');
            retorno.pisPerc = safeGet('PISALIQ');
            retorno.cofinsPerc = safeGet('COFINSALIQ');
        }

    } catch (ex) {
        log.write(
            "Aviso: Falha ao simular tributos do Recurso " +
            recursoChave +
            ". Erro: " +
            ex.message

        );
        throw new Error(ex.message);
    }
    return retorno;

};

/**
 * Motor SQL de busca avançada. Resolve a necessidade de pesquisar por
 * Código Nativo, Código de Barras (EAN) ou parte do Nome (Texto).
 * @private
 */
FikonRecursosService.prototype._obterRecursosBuscaAvancada = function (valorBusca, tipoBusca) {
    var sql = "";
    var valorSeguro = toSqlString(valorBusca);
    var tipo = String(tipoBusca).trim().toUpperCase();

    var colunas = "SELECT R.CHAVE ";

    if (tipo === 'BARCODE') {
        sql = colunas +
            "FROM RECURSO R " +
            "INNER JOIN CODIGO C ON C.MAE = R.CHAVE " +
            "WHERE C.CODIGO = " + valorSeguro + " AND R.INATIVO IS NULL";

    } else if (tipo === 'TEXTO') {
        sql = colunas +
            "FROM RECURSO R " +
            "WHERE UPPER(R.NOME) LIKE UPPER(" + toSqlString('%' + valorBusca + '%') + ") " +
            "AND R.INATIVO IS NULL";

    } else {
        sql = colunas +
            "FROM RECURSO R " +
            "WHERE R.CODIGO = " + valorSeguro + "AND R.INATIVO IS NULL";
    }

    return database.query(sql);
};

/**
 * Consulta os recursos pelo código, retornando um objeto detalhado com as informações do recurso, códigos alternativos, imagens e preço vigente.
 * O método é otimizado para evitar consultas N+1, utilizando caching interno para recursos e preços, e realizando as consultas de forma eficiente.
 * @param {Object} dados - Dados da consulta: codigo (obrigatório), estabelecimento (opcional) e consultarSaldo (opcional, true para incluir estoque).
 * @return {Object|null} Retorna um objeto com as propriedades: chave, codigo, nome, chaveclasse, classeNome, ncm, inativo, cor, modelo, marcaNome, codigos (array de códigos alternativos), imagens (array de imagens), precoVigente (se estabelecimento informado), tabelaChave (se estabelecimento informado) e isPromocional (se estabelecimento informado). Retorna null se o recurso não for encontrado.
 * @throws {Error} Lança exceção se o código do recurso não for informado ou se houver falha ao consultar o recurso ou preços.
 */
FikonRecursosService.prototype.consultarRecursoPorCodigo = function (dados) {
    if (!dados || !dados.codigo) {
        throw new Error("Parâmetro de busca não informado.");
    }

    var dsRecursos = this._obterRecursosBuscaAvancada(dados.codigo, dados.tipoBusca || 'CODIGO');

    if (!dsRecursos || dsRecursos.isEmpty) {
        return [];
    }

    var listaRetorno = [];

    var dsCodigos = classes.getCachedDataSet(-1897054271); /* Códigos */
    dsCodigos.indexFieldNames = "MAE";

    var dsVinculaRecursos = classes.getCachedDataSet(-1896983020); /* Vínculos entre Recursos e Unidades de Medidas */
    dsVinculaRecursos.indexFieldNames = "RECURSO";
    var chavesRecursos = [];
    var recursosUnicos = {};
    for (dsRecursos.first(); !dsRecursos.eof; dsRecursos.next()) {
        var chaveRecursoEncontrado = dsRecursos.num('CHAVE');
        if (!recursosUnicos[chaveRecursoEncontrado]) {
            recursosUnicos[chaveRecursoEncontrado] = true;
            chavesRecursos.push(chaveRecursoEncontrado);
        }
    }

    var estoquesPorRecurso = {};
    if (dados.consultarSaldo == "true") {
        if (!dados.estabelecimento) {
            throw new Error("O parâmetro 'estabelecimento' é obrigatório para consultar saldo.");
        }

        if (chavesRecursos.length > 0) {
            var saldoGlobal = this.consultarSaldoRecursos({
                estabelecimento: dados.estabelecimento,
                recursos: chavesRecursos,
                tipoSaldo: 1
            });
            if (saldoGlobal && saldoGlobal.dados) {
                for (var indiceEstabelecimento = 0; indiceEstabelecimento < saldoGlobal.dados.length; indiceEstabelecimento++) {
                    var estabelecimentoSaldo = saldoGlobal.dados[indiceEstabelecimento];
                    for (var indiceItemEstoque = 0; indiceItemEstoque < estabelecimentoSaldo.itensEstoque.length; indiceItemEstoque++) {
                        var itemEstoque = estabelecimentoSaldo.itensEstoque[indiceItemEstoque];
                        if (!estoquesPorRecurso[itemEstoque.recursoChave]) {
                            estoquesPorRecurso[itemEstoque.recursoChave] = [];
                        }
                        estoquesPorRecurso[itemEstoque.recursoChave].push({
                            estabelecimentoChave: estabelecimentoSaldo.estabelecimentoChave,
                            nomeEstabelecimento: estabelecimentoSaldo.nomeEstabelecimento,
                            itensEstoque: [itemEstoque]
                        });
                    }
                }
            }
        }
    }

    try {
        dsRecursos.first();
        while (!dsRecursos.eof) {
            var recursoChave = dsRecursos.num("CHAVE");
            var item = {
                chave: recursoChave,
                codigo: dsRecursos.str("CHAVE.CODIGO"),
                nome: dsRecursos.str("CHAVE.NOME"),
                chaveclasse: dsRecursos.num("CHAVE.CLASSE"),
                inativo: dsRecursos.str("CHAVE.INATIVO") ? "S" : "N",
                codigos: [],
                imagens: [],
                embalagensDeMovimentacao: [],
                custosETributos: {},
                estoquesPorLoja: []
            };

            var dbKeyRecurso = DBKey.from(recursoChave);
            item.classeNome = DBKey.from(item.chaveclasse).str("NOME");
            item.ncm = dbKeyRecurso.str("CLFISCAL.CODIGO");
            item.cor = dbKeyRecurso.str("COR.NOME");
            item.modelo = dbKeyRecurso.str("MODELO.NOME");
            item.marcaNome = dbKeyRecurso.str("MARCA.NOME");

            item.custosETributos = { custo: 0, icms: 0, encargos: 0 };

            if (dados.estabelecimento && dados.trazerFiscal == 'true') {
                item.custosETributos = this._simularCustosETributos(recursoChave, dados.estabelecimento);

            }
            if (dsCodigos.find(recursoChave)) {
                while (!dsCodigos.eof && dsCodigos.num('MAE') == recursoChave) {
                    item.codigos.push({
                        chave: dsCodigos.num('CHAVE'),
                        codigo: dsCodigos.str('CODIGO'),
                        tipo: dsCodigos.num('CLASSE') ? DBKey.from(dsCodigos.num('CLASSE')).str('NOME') : "Desconhecido"
                    });
                    dsCodigos.next();
                }
            }

            if (dsVinculaRecursos.find(recursoChave)) {
                while (!dsVinculaRecursos.eof &&
                    dsVinculaRecursos.num("RECURSO") == recursoChave) {

                    var chaveUnidade = dsVinculaRecursos.num("UNIDMEDIDA").codigo;

                    item.embalagensDeMovimentacao.push({
                        chaveUnidade: chaveUnidade,
                        codigoUnidade: chaveUnidade ? chaveUnidade.codigo : null,
                        nomeUnidade: chaveUnidade ? chaveUnidade.nome : null,
                        fatorConversao: dsVinculaRecursos.num("VALOR"),
                        isPadrao: dsVinculaRecursos.str("UNIDPADRAO") == "T" ? true : false
                    });

                    dsVinculaRecursos.next();
                }
            }

            var imagens = this._documentStore.getFilesInfo(recursoChave);
            for (var i = 0; i < imagens.length; i++) {
                item.imagens.push({
                    arquivoChave: imagens[i].key,
                    principal: imagens[i].main,
                    url: imagens[i].url
                });
            }

            item.estoquesPorLoja = estoquesPorRecurso[recursoChave] || [];

            if (dados.estabelecimento) {
                var preco = this._pegaPrecoVigente(recursoChave, item.chaveclasse, dados.estabelecimento);
                item.precoVigente = preco.precoVigente;
                item.precoSecundario = preco.precoSecundario;
                item.tabelaChave = preco.tabelaChave;
                item.tabelaSecundariaChave = preco.tabelaSecundariaChave;
                item.isPromocional = preco.isPromocional;
            }

            listaRetorno.push(item);
            dsRecursos.next();
        }
    } catch (e) {
        throw new Error(e);
    }


    return listaRetorno;
};

/**
 * Lê o código de procedência do payload. Aceita 'procedenci' (contrato documentado, mesmo nome do
 * atualizarRecurso e do AcalRecursoService) e, por compatibilidade, 'procedencia'.
 * O número 0 vale como código (o IntegradorFikon manda '0' ou '2').
 * @param {Object} registro Payload recebido.
 * @returns {string|null|undefined} undefined quando o campo não veio; null quando veio vazio;
 *   senão o código como texto, sem espaços nas pontas.
 * @private
 */
FikonRecursosService.prototype._lerCodigoProcedencia = function (registro) {
    var valor = registro.procedenci !== undefined ? registro.procedenci : registro.procedencia;
    if (valor === undefined) {
        return undefined;
    }
    if (valor === null || String(valor).trim() === '') {
        return null;
    }
    return String(valor).trim();
};

/**
 * Resolve a chave da procedência pelo código fiscal (CODTABFISC) e, se não achar, pelo CODIGO.
 * O estado do cache compartilhado é restaurado. Não usa o pegarChaveRegistro: nesta classe ele depende
 * de _cacheChaves/_dadaSetsCacheLocal/instanciaClasseBase, que ninguém cria (revisão do Douglas, 10/12/2026).
 * @param {string} codigo Código lido por _lerCodigoProcedencia.
 * @returns {number} Chave da procedência.
 * @throws {Error} Quando a procedência não está cadastrada.
 * @private
 */
FikonRecursosService.prototype._resolverProcedencia = function (codigo) {
    var procedencias = classes.getCachedDataSet(-2007677000 /* Códigos de Procedência */);
    var estado = procedencias.backupState();
    var chave = null;
    try {
        procedencias.indexFieldNames = 'CODTABFISC';
        if (procedencias.find(codigo)) {
            chave = procedencias.num('CHAVE');
        } else {
            procedencias.indexFieldNames = 'CODIGO';
            if (procedencias.find(codigo)) {
                chave = procedencias.num('CHAVE');
            }
        }
    } finally {
        procedencias.restoreState(estado);
    }
    if (!chave) {
        throw new Error("Procedência '" + codigo + "' não cadastrada em Códigos de Procedência " +
            "(procurada pelo código fiscal e pelo código).");
    }
    return chave;
};

/**
 * Cadastra um novo recurso no sistema, validando os dados de entrada, resolvendo as chaves relacionadas (classe, cor, tamanho, modelo, fabricante) e garantindo a integridade referencial.
 * O método é otimizado para evitar consultas N+1, utilizando caching interno para validação e resolução de chaves, e realizando as operações de forma eficiente.
 * @param {Object} registro - Objeto representando os dados do recurso a ser cadastrado, com as propriedades: codigo (obrigatório), nome (obrigatório), classe (obrigatório, pode ser chave ou nome), cor (opcional), tamanho (opcional), modelo (opcional), fabricante (opcional, pode ser chave ou nome), unidmedida (opcional, deve existir no cache), clfiscal (opcional, deve existir no cache), procedenci (opcional, código fiscal ou código; 'procedencia' também é aceito) e marca (opcional, deve existir no cache).
 * @return {Object} Retorna um objeto com a propriedade chave, representando a chave do recurso cadastrado.
 * @throws {Error} Lança exceção se os dados obrigatórios não forem informados, se as referências (classe, cor, tamanho, modelo, fabricante, procedência) não forem encontradas ou se houver falha ao cadastrar o recurso.
 */
FikonRecursosService.prototype.cadastrarRecurso = function (registro) {
    if (!registro || !registro.codigo || !registro.nome || !registro.classe) {
        throw new Error("Código, nome e classe do recurso são obrigatórios.");
    }

    var recursos = classes.getCachedDataSet(-1897050565 /* Materiais e Produtos */);
    var estadoRecursos = recursos.backupState();
    var codigoExiste;
    try {
        recursos.indexFieldNames = "CODIGO";
        codigoExiste = recursos.find(registro.codigo);
    } finally {
        recursos.restoreState(estadoRecursos);
    }

    if (codigoExiste) {
        return this.atualizarRecurso(registro);
    }

    var cachesMapeados = [
        { campoPayload: 'unidmedida', cache: this._unidesDeMedida, nomeAmigavel: 'Unidade de medida' },
        { campoPayload: 'clfiscal', cache: this._classificoesFiscais, nomeAmigavel: 'Classificação fiscal' }
    ];

    var erros = [];
    cachesMapeados.forEach(function (mapa) {
        if (registro[mapa.campoPayload] && !mapa.cache.find(registro[mapa.campoPayload])) {
            erros.push(mapa.nomeAmigavel + " '" + registro[mapa.campoPayload] + "' não cadastrada.");
        }
    });

    if (erros.length) {
        throw new Error(erros.join("; "));
    }

    var chaveClasse = this._procurarClasseRecurso(registro.classe);
    var dsAtributos = dbCache.newTableStructure("TABELA");
    dsAtributos.insertWithKey = true;

    var chaveCor = this._procurarOuCriarAtributoTabela(registro.cor, -1898190379 /* Cores */, dsAtributos);
    var chaveTamanho = this._procurarOuCriarAtributoTabela(registro.tamanho, -1897052082 /* Tamanhos */, dsAtributos);
    var chaveModelo = this._procurarOuCriarAtributoTabela(registro.modelo, -1898188409 /* Modelos */, dsAtributos);
    var chaveMarca = this._procurarOuCriarAtributoTabela(registro.marca, -1897051496 /* Marcas */, dsAtributos);

    var chaveFabricante = this._procurarFabricante(registro.fabricante);

    /* Antes lia registro.procedencia, mas o contrato (e o atualizarRecurso) usa 'procedenci':
       todo recurso novo desta rota ficava sem procedência. */
    var codigoProcedencia = this._lerCodigoProcedencia(registro);
    var procedencia = codigoProcedencia ? this._resolverProcedencia(codigoProcedencia) : null;

    var dsRecurso = dbCache.newTableStructure("RECURSO");
    dsRecurso.insertWithKey = true;
    dsRecurso.append();

    var camposDiretos = [
        { campoPayload: 'codigo', campoBanco: 'codigo', conversor: String },
        { campoPayload: 'nome', campoBanco: 'nome', conversor: String },
        { campoPayload: 'descricaogenerica', campoBanco: 'descricaogenerica', conversor: String },
        { campoPayload: 'referenciaPrincipal', campoBanco: 'referenciaprincipal', conversor: String },
        { campoPayload: 'referenciaFabrica', campoBanco: 'reffabrica', conversor: String },
        { campoPayload: 'altura', campoBanco: 'altura', conversor: String },
        { campoPayload: 'largura', campoBanco: 'largura', conversor: String },
        { campoPayload: 'comprimento', campoBanco: 'comprimento', conversor: String },
        { campoPayload: 'pesbruunid', campoBanco: 'pesbruunid', conversor: String },
        { campoPayload: 'pesliqunid', campoBanco: 'pesliqunid', conversor: String }
    ];

    camposDiretos.forEach(function (mapa) {
        if (registro[mapa.campoPayload]) {
            dsRecurso.setField(mapa.campoBanco, mapa.conversor(registro[mapa.campoPayload]));
        }
    });

    var chavesResolvidas = [
        { campoPayload: 'classe', campoBanco: 'classe', valorResolvido: chaveClasse },
        { campoPayload: 'cor', campoBanco: 'cor', valorResolvido: chaveCor },
        { campoPayload: 'tamanho', campoBanco: 'tamanho', valorResolvido: chaveTamanho },
        { campoPayload: 'modelo', campoBanco: 'modelo', valorResolvido: chaveModelo },
        { campoPayload: 'marca', campoBanco: 'marca', valorResolvido: chaveMarca },
        { campoPayload: 'fabricante', campoBanco: 'fabricante', valorResolvido: chaveFabricante },
        { campoPayload: 'procedenci', campoBanco: 'procedenci', valorResolvido: procedencia }
    ];

    chavesResolvidas.forEach(function (mapa) {
        if (mapa.valorResolvido) {
            dsRecurso.setField(mapa.campoBanco, mapa.valorResolvido);
        }
    });

    cachesMapeados.forEach(function (mapa) {
        if (registro[mapa.campoPayload]) {
            dsRecurso.setField(mapa.campoPayload, mapa.cache.num('CHAVE'));
        }
    });

    dsRecurso.post();

    var dsCodigo = this._processarCodigosAdicionais(dsRecurso.chave, registro.codigos);
    var dsFornecedor = this._processarFornecedores(dsRecurso.chave, registro.fornecedores);
    var dsFator = this._processarFatores(dsRecurso.chave, registro.fatores);
    var datasetsParaGravar = [dsRecurso];

    if (!dsAtributos.isEmpty) {
        datasetsParaGravar.push(dsAtributos);
    }
    if (dsCodigo) datasetsParaGravar.push(dsCodigo);

    if (dsFornecedor) datasetsParaGravar.push(dsFornecedor);

    if (dsFator) datasetsParaGravar.push(dsFator);

    var versao = database.applyUpdates(datasetsParaGravar);

    if (versao) {
        return { chave: dsRecurso.chave, versao: versao };
    } else {
        throw new Error("Produto não cadastrado!");
    }
};

/**
 * Atualiza um recurso existente no sistema, validando os dados de entrada, resolvendo as chaves relacionadas (classe, cor, tamanho, modelo, fabricante) e garantindo a integridade referencial.
 * O método é otimizado para evitar consultas N+1, utilizando caching interno para validação e resolução de chaves, e realizando as operações de forma eficiente.
 * @param {Object} registro - Objeto representando os dados do recurso a ser atualizado, com as propriedades: chave (obrigatório), codigo (opcional), nome (opcional), classe (opcional, pode ser chave ou nome), cor (opcional), tamanho (opcional), modelo (opcional), fabricante (opcional, pode ser chave ou nome), unidmedida (opcional, deve existir no cache), clfiscal (opcional, deve existir no cache), procedenci (opcional, deve existir no cache) e marca (opcional, deve existir no cache).
 * @return {Object} Retorna um objeto com a propriedade chave, representando a chave do recurso atualizado.
 * @throws {Error} Lança exceção se a chave do recurso não for informada, se as referências (classe, cor, tamanho, modelo, fabricante) não forem encontradas ou se houver falha ao atualizar o recurso.
 */
FikonRecursosService.prototype.atualizarRecurso = function atualizarRecurso(registro) {
    if (!registro || !registro.codigo) {
        throw new Error("Codigo do recurso é obrigatória para atualização.");
    }

    var recursos = classes.getCachedDataSet(-1897050565 /* Materiais e Produtos */);
    recursos.indexFieldNames = "CODIGO";
    recursos.automaticApplyUpdates = false;
    var recursoDBKey;

    if (recursos.find(registro.codigo)) {
        recursoDBKey = DBKey.from(recursos.chave);
    } else {
        recursoDBKey = DBKey.from(registro.chave);
    }

    var recursoClasseAtual = recursoDBKey.num('CLASSE');

    if (!recursoClasseAtual || !classes.isChildOf(recursoClasseAtual, -1897050565 /* Materiais e Produtos */)) {
        throw new Error("A chave informada não pertence a um recurso válido.");
    }

    if (!recursos.findKey(recursoDBKey)) {
        throw new Error("Recurso não encontrado.");
    }

    var cachesMapeados = [
        { campoPayload: 'unidmedida', cache: this._unidesDeMedida, nomeAmigavel: 'Unidade de medida' },
        { campoPayload: 'clfiscal', cache: this._classificoesFiscais, nomeAmigavel: 'Classificação fiscal' }


    ];

    var erros = [];
    cachesMapeados.forEach(function (mapa) {
        if (registro[mapa.campoPayload] && !mapa.cache.find(registro[mapa.campoPayload])) {
            erros.push(mapa.nomeAmigavel + " '" + registro[mapa.campoPayload] + "' não cadastrada.");
        }
    });

    if (erros.length) {
        throw new Error(erros.join("; "));
    }

    var chaveClasse = null;
    if (registro.classe !== undefined) {
        if (!registro.classe) throw new Error("A classe do recurso não pode ser vazia.");
        chaveClasse = this._procurarClasseRecurso(registro.classe);
    }

    var dsAtributos = dbCache.newTableStructure("TABELA");
    dsAtributos.insertWithKey = true;
    var chaveCor = registro.cor !== undefined ? this._procurarOuCriarAtributoTabela(registro.cor, -1898190379 /*Cores */, dsAtributos) : null;
    var chaveTamanho = registro.tamanho !== undefined ? this._procurarOuCriarAtributoTabela(registro.tamanho, -1897052082, dsAtributos) : null;
    var chaveModelo = registro.modelo !== undefined ? this._procurarOuCriarAtributoTabela(registro.modelo, -1898188409, dsAtributos) : null;
    var chaveMarca = registro.marca !== undefined ? this._procurarOuCriarAtributoTabela(registro.marca, -1897051496, dsAtributos) : null;

    var chaveFabricante = registro.fabricante !== undefined ? this._procurarFabricante(registro.fabricante) : null;
    var procedencia = null;

    this._procedenciaCacheLocal = classes.getCachedDataSet(
        -2007677000 /* Códigos de procedência */
    );

    if (registro.procedenci) {
        this._procedenciaCacheLocal.indexFieldNames = 'CODTABFISC';

        if (this._procedenciaCacheLocal.find(registro.procedenci)) {
            procedencia = this._procedenciaCacheLocal.chave;
        } else {
            procedencia = this.pegarChaveRegistro('PROCEDENCI', registro.procedenci);
        }
    }

    recursos.edit();

    var camposDiretos = [
        { campoPayload: 'codigo', campoBanco: 'codigo', conversor: String, ignorarSeVazio: true },
        { campoPayload: 'nome', campoBanco: 'nome', conversor: String, ignorarSeVazio: true },
        { campoPayload: 'descricaogenerica', campoBanco: 'descricaogenerica', conversor: String, ignorarSeVazio: true },
        { campoPayload: 'referenciaPrincipal', campoBanco: 'referenciaprincipal', conversor: String, ignorarSeVazio: false },
        { campoPayload: 'referenciaFabrica', campoBanco: 'reffabrica', conversor: String, ignorarSeVazio: false },
        { campoPayload: 'altura', campoBanco: 'altura', conversor: String, ignorarSeVazio: false },
        { campoPayload: 'largura', campoBanco: 'largura', conversor: String, ignorarSeVazio: false },
        { campoPayload: 'comprimento', campoBanco: 'comprimento', conversor: String, ignorarSeVazio: false },
        { campoPayload: 'pesbruunid', campoBanco: 'pesbruunid', conversor: String, ignorarSeVazio: false },
        { campoPayload: 'pesliqunid', campoBanco: 'pesliqunid', conversor: String, ignorarSeVazio: false }
    ];

    camposDiretos.forEach(function (mapa) {
        if (mapa.ignorarSeVazio) {
            if (registro[mapa.campoPayload]) {
                recursos.setField(mapa.campoBanco, mapa.conversor(registro[mapa.campoPayload]));
            }
        } else {
            if (registro[mapa.campoPayload] !== undefined) {
                var valorEnviado = registro[mapa.campoPayload];
                recursos.setField(mapa.campoBanco, valorEnviado ? mapa.conversor(valorEnviado) : null);
            }
        }
    });

    var chavesResolvidas = [
        { campoPayload: 'classe', campoBanco: 'classe', valorResolvido: chaveClasse, ignorarSeVazio: true },
        { campoPayload: 'cor', campoBanco: 'cor', valorResolvido: chaveCor, ignorarSeVazio: false },
        { campoPayload: 'tamanho', campoBanco: 'tamanho', valorResolvido: chaveTamanho, ignorarSeVazio: false },
        { campoPayload: 'modelo', campoBanco: 'modelo', valorResolvido: chaveModelo, ignorarSeVazio: false },
        { campoPayload: 'marca', campoBanco: 'marca', valorResolvido: chaveMarca, ignorarSeVazio: false },
        { campoPayload: 'fabricante', campoBanco: 'fabricante', valorResolvido: chaveFabricante, ignorarSeVazio: false },
        { campoPayload: 'procedenci', campoBanco: 'procedenci', valorResolvido: procedencia, ignorarSeVazio: false }
    ];

    chavesResolvidas.forEach(function (mapa) {
        if (registro[mapa.campoPayload] !== undefined) {
            if (mapa.ignorarSeVazio && !registro[mapa.campoPayload]) return;
            recursos.setField(mapa.campoBanco, mapa.valorResolvido);
        }
    });

    cachesMapeados.forEach(function (mapa) {
        if (registro[mapa.campoPayload] !== undefined) {
            var valorEnviado = registro[mapa.campoPayload];
            recursos.setField(mapa.campoPayload, valorEnviado ? mapa.cache.num('CHAVE') : null);
        }
    });

    recursos.post();

    var dsCodigo = this._processarCodigosAdicionais(recursos.chave, registro.codigos);
    var dsFornecedor = this._processarFornecedores(recursos.chave, registro.fornecedores);
    var dsFator = this._processarFatores(recursos.chave, registro.fatores);
    var datasetsParaGravar = [recursos];
    if (!dsAtributos.isEmpty) {
        datasetsParaGravar.push(dsAtributos);
    }
    if (dsCodigo) datasetsParaGravar.push(dsCodigo);

    if (dsFornecedor) datasetsParaGravar.push(dsFornecedor);

    if (dsFator) datasetsParaGravar.push(dsFator);

    var versao = database.applyUpdates(datasetsParaGravar);

    if (versao) {
        return { chave: recursos.chave, versao: versao };
    } else {
        throw new Error("Produto não alterado!");
    }
};

/**
 * Cadastra um novo preço para um recurso em um estabelecimento, validando os dados de entrada, verificando a tabela de preço e encerrando o preço vigente se necessário.
 * O método é otimizado para evitar consultas N+1, utilizando caching interno para recursos e preços, e realizando as operações de forma eficiente.
 * @param {string|number} recursoChave - A chave do recurso para o qual o preço será cadastrado.
 * @param {string|number} estabelecimento - A chave do estabelecimento para o qual o preço será cadastrado.
 * @param {string|number} novoPreco - O novo preço a ser cadastrado, que deve ser um valor numérico válido.
 * @return {Object} Retorna um objeto com as propriedades: chaveNovoFator (a chave do novo registro de fator criado) e tabelaAlvo (a chave da tabela de preço onde o fator foi cadastrado).
 * @throws {Error} Lança exceção se a tabela de preço for inválida, se o recurso não tiver uma classe válida, se o novo preço for inválido ou se houver falha ao cadastrar o novo preço.
 */
FikonRecursosService.prototype.cadastrarNovoPreco = function (recursoCodigo, estabelecimento, novoPreco) {
    var tabelaChaveNum = this.configuracao.tabelaPadrao;

    if (!tabelaChaveNum) {
        throw new Error("Tabela de preço informada inválida.");
    }

    var tabelaDBKey = DBKey.from(Number(tabelaChaveNum));
    if (classes.isChildOf(tabelaDBKey.num('CLASSE'), -1894333856 /* Promocional */)) {
        throw new Error("Não é permitido cadastrar preço em tabela promocional.");
    }

    if (isNaN(Number(novoPreco))) {
        throw new Error("Novo preço inválido.");
    }

    var dsFator = classes.getCachedDataSet(-1897053444) /* Fatores */;
    dsFator.automaticApplyUpdates = false;
    var recursos = classes.getCachedDataSet(-1897050565 /* Materiais e Produtos */);
    recursos.indexFieldNames = "CODIGO";
    var recursoDBKey;

    if (recursos.find(recursoCodigo)) {
        recursoDBKey = DBKey.from(recursos.num("CHAVE"));
    } else {
        throw new Error("Não foi possivel encontrar uma chave valida, para o codigo informado!");
    }
    var recursoClasse = recursoDBKey.num('CLASSE');

    if (!recursoClasse) {
        throw new Error("O recurso informado não possui classe válida ou não existe.");
    }

    var dataHoraAtual = dbCache.dbDate;
    var horaAtualStr = dataHoraAtual.toString('hh:nn:ss');

    this._prepararEngineDePreco(recursoDBKey, recursoClasse, estabelecimento);
    this._preco.tabelaFator = tabelaChaveNum;
    var fatorVigente = this._preco.consulta();

    var fatorParaEncerrar = null;
    var classeAlvo = -1894333823; /* Normal */

    if (fatorVigente && fatorVigente.chave && fatorVigente.chave.tabfator === tabelaChaveNum) {
        fatorParaEncerrar = fatorVigente.chave.chave;
        classeAlvo = fatorVigente.chave.classe;
    }

    if (fatorParaEncerrar) {
        dsFator.indexFieldNames = 'CHAVE';
        if (dsFator.find(fatorParaEncerrar)) {
            dsFator.edit();
            dsFator.fim = dataHoraAtual;
            dsFator.fimh = horaAtualStr;
            dsFator.post();
        }
    }
    dsFator.insertWithKey = true;
    dsFator.append();
    dsFator.tabfator = tabelaChaveNum;
    dsFator.recursoorig = recursoDBKey;
    dsFator.fator = Number(novoPreco);
    dsFator.inicio = dataHoraAtual;
    dsFator.inicioh = horaAtualStr;
    dsFator.classe = classeAlvo;
    dsFator.usuario = session.userKey.entidade;
    dsFator.post();

    dsFator.applyUpdates();

    return {
        chaveNovoFator: dsFator.chave,
        tabelaAlvo: tabelaChaveNum
    };
};

/**
 * Consulta o saldo de recursos por estabelecimento, recurso e lote, retornando um objeto estruturado com as informações de saldo total e detalhes de lotes para cada recurso em cada estabelecimento.
 * O método é otimizado para evitar consultas N+1, utilizando caching interno para estabelecimentos, recursos e lotes, e realizando as consultas de forma eficiente.
 * @param {Object} dados - Objeto representando os dados de consulta, com as propriedades: tipoSaldo (opcional, 1 para saldo total, 2 para saldo reservado, 3 para saldo disponível), paginacao (opcional, com as propriedades pagina e porPagina para controle de paginação).
 * @return {Object} Retorna um objeto com as propriedades: dados (array de estabelecimentos, cada um contendo nome e array de recursos, cada recurso contendo nome, saldoTotal e array de lotes com detalhes) e paginacao (se os dados de paginação forem fornecidos, retorna informações sobre a página atual, total de registros e total de páginas).
 * @throws {Error} Lança exceção se houver falha ao consultar os saldos de recursos ou se os dados de entrada forem inválidos.
 */
FikonRecursosService.prototype.consultarSaldoRecursos = function (dados) {
    var dsSaldo = this._obtemSaldoRecurso(dados);
    var dsLotes = classes.getCachedDataSet(-1899927727 /* Lotes */);

    var mapaEstabelecimentos = {};
    var listaEstabelecimentos = [];

    var cacheNomesEstab = {};
    var cacheNomesRecurso = {};

    dsSaldo.first();
    while (!dsSaldo.eof) {
        var deposito = dsSaldo.num('DEPOSITO');
        var recChave = dsSaldo.num('RECURSO');
        var loteChave = dsSaldo.num('LOTE');
        var qtd = dsSaldo.num('QUANTIDADE');

        if (dsSaldo.findField('QTDRESERVADA') > -1) {
            qtd = Math.decimalRound(qtd - dsSaldo.num('QTDRESERVADA'), 4);
        } else {
            qtd = Math.decimalRound(qtd, 4);
        }

        if (dados.tipoSaldo !== 2 && qtd <= 0) {
            dsSaldo.next();
            continue;
        }

        if (!mapaEstabelecimentos[deposito]) {
            if (deposito && !cacheNomesEstab[deposito]) {
                cacheNomesEstab[deposito] = DBKey.from(deposito).str('NOME');
            }
            mapaEstabelecimentos[deposito] = {
                estabelecimentoChave: deposito,
                nomeEstabelecimento: deposito ? cacheNomesEstab[deposito] : "Geral",
                itensEstoque: {}
            };
            listaEstabelecimentos.push(mapaEstabelecimentos[deposito]);
        }

        var estabObj = mapaEstabelecimentos[deposito];
        if (!estabObj.itensEstoque[recChave]) {
            if (recChave && !cacheNomesRecurso[recChave]) {
                cacheNomesRecurso[recChave] = DBKey.from(recChave).str('NOME');
            }
            estabObj.itensEstoque[recChave] = {
                recursoChave: recChave,
                nomeRecurso: recChave ? cacheNomesRecurso[recChave] : "Desconhecido",
                saldoTotal: 0,
                lotesMap: {}
            };
        }

        var recObj = estabObj.itensEstoque[recChave];
        recObj.saldoTotal = Math.decimalRound(recObj.saldoTotal + qtd, 4);

        if (loteChave) {
            if (!recObj.lotesMap[loteChave]) {
                recObj.lotesMap[loteChave] = {
                    loteChave: loteChave,
                    codigoLote: "",
                    nomeLote: "",
                    validade: null,
                    quantidade: 0
                };
            }
            recObj.lotesMap[loteChave].quantidade = Math.decimalRound(recObj.lotesMap[loteChave].quantidade + qtd, 4);
        }

        dsSaldo.next();
    }

    var bkpLotes = dsLotes.bookmark;
    try {
        dsLotes.indexFieldNames = "CHAVE";

        var resultadoFinal = listaEstabelecimentos.map(function (estab) {
            var arrayItens = [];
            for (var keyRecurso in estab.itensEstoque) {
                recObj = estab.itensEstoque[keyRecurso];
                var arrayLotes = [];

                for (var keyLote in recObj.lotesMap) {
                    var loteItem = recObj.lotesMap[keyLote];

                    if (dsLotes.findKey(Number(keyLote))) {
                        loteItem.codigoLote = dsLotes.str('CODIGO');
                        loteItem.nomeLote = dsLotes.str('NOME');
                        var validade = dsLotes.str('VALIDADE');
                        loteItem.validade = validade ? validade.toString('YYYY-MM-DD') : null;
                    }
                    arrayLotes.push(loteItem);
                }

                recObj.lotes = arrayLotes;
                delete recObj.lotesMap;

                arrayItens.push(recObj);
            }
            return {
                estabelecimentoChave: estab.estabelecimentoChave,
                nomeEstabelecimento: estab.nomeEstabelecimento,
                itensEstoque: arrayItens
            };
        });
    } finally {
        dsLotes.bookmark = bkpLotes;
    }
    var infoPaginacao = null;
    if (dados.paginacao && dados.paginacao.pagina && dados.paginacao.porPagina) {
        var pagina = Number(dados.paginacao.pagina);
        var porPagina = Number(dados.paginacao.porPagina);
        var totalRegistros = resultadoFinal.length;
        var totalPaginas = Math.ceil(totalRegistros / porPagina);

        var inicioIndex = (pagina - 1) * porPagina;
        var fimIndex = inicioIndex + porPagina;

        resultadoFinal = resultadoFinal.slice(inicioIndex, fimIndex);

        infoPaginacao = {
            pagina: pagina,
            porPagina: porPagina,
            totalRegistros: totalRegistros,
            totalPaginas: totalPaginas
        };
    }

    return {
        dados: resultadoFinal,
        paginacao: infoPaginacao
    };
};

/**
 * Adiciona ao filtro os registros de atributo referenciados por recursos ativos.
 * @param {number} classeAtributo Classe do cache que contém os atributos.
 * @param {string} campoRecurso Campo do recurso que referencia o atributo.
 * @param {Array<Object>} destino Lista de filtros a preencher.
 * @param {DataSet} dsRecursos Cache de recursos usado para validar a referência.
 * @returns {void}
 * @private
 */
FikonRecursosService.prototype.adicionarAtributosEmUso = function (classeAtributo, campoRecurso, destino, dsRecursos) {
    var dsAtributos = classes.getCachedDataSet(classeAtributo);
    var state = dsRecursos.backupState();
    try {
        dsRecursos.filter = 'javascript:!ds.inativo';
        dsRecursos.indexFieldNames = campoRecurso;

        for (dsAtributos.first(); !dsAtributos.eof; dsAtributos.next()) {
            var chaveAtributo = dsAtributos.num('CHAVE');
            if (chaveAtributo && dsRecursos.find(chaveAtributo)) {
                destino.push({
                    chave: chaveAtributo,
                    nome: dsAtributos.str('NOME')
                });
            }
        }
    } finally {
        dsRecursos.restoreState(state);
    }
};

/**
 * Retorna uma lista unificada de parâmetros para alimentar as caixas de filtragem (ComboBox) do App.
 * Agrupa Fornecedores, Linhas, Famílias, Grupos(Modelos), Tamanhos, Cores e Marcas que estão
 * efetivamente em uso nos recursos ativos.
 * Otimizado utilizando DBKey.from() para resolver nomes em memória (Cache) em vez de JOINs no BD.
 *
 * @returns {Object} Dicionário com arrays de fornecedores, linhas, familias, grupos, tamanhos, cores, marcas e referências
 */
FikonRecursosService.prototype.listarFiltros = function () {
    var filtrosRetorno = {
        fornecedores: [],
        linhas: [],
        familias: [],
        grupos: [],
        tamanhos: [],
        cores: [],
        marcas: [],
        referenciasFornecedor: []
    };

    var dsRecursos = classes.getCachedDataSet(-1897050565 /* Materiais e Produtos */);
    var referenciasUsadas = {};

    this.adicionarAtributosEmUso(-1897051496 /* Marcas */, 'MARCA', filtrosRetorno.marcas, dsRecursos);
    this.adicionarAtributosEmUso(-1898190379 /* Cores */, 'COR', filtrosRetorno.cores, dsRecursos);
    this.adicionarAtributosEmUso(-1897052082 /* Tamanhos */, 'TAMANHO', filtrosRetorno.tamanhos, dsRecursos);
    this.adicionarAtributosEmUso(-1898188409 /* Modelos */, 'MODELO', filtrosRetorno.grupos, dsRecursos);

    var bkpRecursosFornecedorBookmark = dsRecursos.bookmark;
    var bkpRecursosFornecedorIndex = dsRecursos.indexFieldNames;
    var bkpRecursosFornecedorFilter = dsRecursos.filter;
    try {
        dsRecursos.filter = 'javascript:!ds.inativo';
        dsRecursos.indexFieldNames = 'REFFABRICA';
        for (dsRecursos.first(); !dsRecursos.eof; dsRecursos.next()) {
            var referencia = dsRecursos.str('REFFABRICA');
            if (referencia) referenciasUsadas[referencia] = true;
        }
    } finally {
        dsRecursos.filter = bkpRecursosFornecedorFilter;
        dsRecursos.indexFieldNames = bkpRecursosFornecedorIndex;
        dsRecursos.bookmark = bkpRecursosFornecedorBookmark;
    }

    var dsCodigos = classes.getCachedDataSet(-1897054271 /* Códigos */);
    var bkpCodigosBookmark = dsCodigos.bookmark;
    var bkpCodigosIndex = dsCodigos.indexFieldNames;
    var bkpRecursosCodigosBookmark = dsRecursos.bookmark;
    var bkpRecursosCodigosIndex = dsRecursos.indexFieldNames;
    var bkpRecursosCodigosFilter = dsRecursos.filter;
    try {
        dsCodigos.indexFieldNames = 'CLASSE';
        dsRecursos.filter = 'javascript:!ds.inativo';
        dsRecursos.indexFieldNames = 'CHAVE';
        for (dsCodigos.find(-1897054199); !dsCodigos.eof && dsCodigos.num('CLASSE') === -1897054199; dsCodigos.next()) {
            if (!dsRecursos.findKey(dsCodigos.num('MAE'))) continue;

            var codigoReferencia = dsCodigos.str('CODIGO');
            if (codigoReferencia) referenciasUsadas[codigoReferencia] = true;
        }
    } finally {
        dsCodigos.bookmark = bkpCodigosBookmark;
        dsCodigos.indexFieldNames = bkpCodigosIndex;
        dsRecursos.filter = bkpRecursosCodigosFilter;
        dsRecursos.indexFieldNames = bkpRecursosCodigosIndex;
        dsRecursos.bookmark = bkpRecursosCodigosBookmark;
    }

    for (var referenciaUsada in referenciasUsadas) {
        filtrosRetorno.referenciasFornecedor.push(referenciaUsada);
    }

    var dsFornecedores = classes.getCachedDataSet(-2007888000 /* Fornecedores */);
    var bkpFornecedoresBookmark = dsFornecedores.bookmark;
    var bkpFornecedoresIndex = dsFornecedores.indexFieldNames;
    var bkpRecursosFornecedoresBookmark = dsRecursos.bookmark;
    var bkpRecursosFornecedoresIndex = dsRecursos.indexFieldNames;
    var bkpRecursosFornecedoresFilter = dsRecursos.filter;
    try {
        dsRecursos.filter = 'javascript:!ds.inativo';
        dsRecursos.indexFieldNames = 'FABRICANTE';
        for (dsFornecedores.first(); !dsFornecedores.eof; dsFornecedores.next()) {
            var chaveFornecedorCache = dsFornecedores.num('CHAVE');
            if (chaveFornecedorCache && dsRecursos.find(chaveFornecedorCache)) {
                filtrosRetorno.fornecedores.push({
                    chave: chaveFornecedorCache,
                    nome: dsFornecedores.str('APELIDO') || dsFornecedores.str('NOME')
                });
            }
        }
    } finally {
        dsFornecedores.bookmark = bkpFornecedoresBookmark;
        dsFornecedores.indexFieldNames = bkpFornecedoresIndex;
        dsRecursos.filter = bkpRecursosFornecedoresFilter;
        dsRecursos.indexFieldNames = bkpRecursosFornecedoresIndex;
        dsRecursos.bookmark = bkpRecursosFornecedoresBookmark;
    }

    var CHAVE_REVENDA = -1897000381; /* Produtos para Revenda */
    var dsTodasClasses = classes.getCachedDataSet(-2090000000); /* Classes */
    var cacheLinhas = {};
    var cacheFamilias = {};

    var bkpClassesBookmark = dsTodasClasses.bookmark;
    var bkpClassesIndex = dsTodasClasses.indexFieldNames;
    var bkpHierarquiaRecursosBookmark = dsRecursos.bookmark;
    var bkpHierarquiaRecursosIndex = dsRecursos.indexFieldNames;
    var bkpHierarquiaRecursosFilter = dsRecursos.filter;
    try {
        dsRecursos.filter = 'javascript:!ds.inativo';
        dsRecursos.indexFieldNames = 'CLASSE';
        var classesDeRecursos = classes.getChildren(-1897050565 /* Materiais e Produtos */).split(',');
        for (var i = 0; i < classesDeRecursos.length; i++) {
            var classeAtual = Number(classesDeRecursos[i]);
            if (!classeAtual || !dsRecursos.find(classeAtual)) continue;
            var caminhoClasses = [];
            while (classeAtual && classeAtual !== CHAVE_REVENDA) {
                var pertenceARevenda = classes.isChildOf(classeAtual, CHAVE_REVENDA);
                if (!pertenceARevenda) {
                    break;
                }
                if (!dsTodasClasses.findKey(classeAtual)) {
                    break;
                }

                caminhoClasses.push(classeAtual);
                classeAtual = dsTodasClasses.num('MAE');
            }

            if (classeAtual !== CHAVE_REVENDA || caminhoClasses.length === 0) continue;

            var chaveLinha = caminhoClasses[caminhoClasses.length - 1];
            if (!cacheLinhas[chaveLinha] && dsTodasClasses.findKey(chaveLinha)) {
                cacheLinhas[chaveLinha] = { chave: chaveLinha, nome: dsTodasClasses.str('NOME') };
            }

            if (caminhoClasses.length > 1) {
                var chaveFamilia = caminhoClasses[caminhoClasses.length - 2];
                if (!cacheFamilias[chaveFamilia] && dsTodasClasses.findKey(chaveFamilia)) {
                    cacheFamilias[chaveFamilia] = {
                        chave: chaveFamilia,
                        nome: dsTodasClasses.str('NOME'),
                        linhaAssociada: chaveLinha
                    };
                }
            }
        }
    } finally {
        dsTodasClasses.bookmark = bkpClassesBookmark;
        dsTodasClasses.indexFieldNames = bkpClassesIndex;
        dsRecursos.filter = bkpHierarquiaRecursosFilter;
        dsRecursos.indexFieldNames = bkpHierarquiaRecursosIndex;
        dsRecursos.bookmark = bkpHierarquiaRecursosBookmark;
    }

    for (var chaveL in cacheLinhas) {
        filtrosRetorno.linhas.push(cacheLinhas[chaveL]);
    }
    for (var chaveF in cacheFamilias) {
        filtrosRetorno.familias.push(cacheFamilias[chaveF]);
    }

    return filtrosRetorno;
};

/**
 * Realiza a pesquisa avançada (Filtro Facetado) no catálogo de recursos.
 * Recebe nomes nos filtros (Strings), traduz para IDs nativos em memória, e busca os produtos.
 * 
 * @param {Object} filtros - Payload contendo arrays de NOMES para os filtros.
 * @returns {Array} Lista de produtos resumida (Cards da vitrine).vfs
 */
FikonRecursosService.prototype.pesquisarRecursosPorFiltros = function (filtros) {

    var sql =
        "SELECT DISTINCT R.CHAVE, R.CODIGO, R.NOME, R.CLASSE, R.FABRICANTE \n" +
        "FROM RECURSO R \n";

    var joins = "";
    var where = ["R.INATIVO IS NULL"];

    if (filtros.fornecedores && filtros.fornecedores.length > 0) {
        var chavesForn = this._traduzirNomesParaChaves(filtros.fornecedores, -2007888000 /* Fornecedores */);
        if (chavesForn.length === 0) return [];
        where.push(queryUtilities.clauseWhereOfKeys("", "R.FABRICANTE", chavesForn));
    }
    if (filtros.marcas && filtros.marcas.length > 0) {
        var chavesMarcas = this._traduzirNomesParaChaves(filtros.marcas, -1897051496 /* Marcas */);
        if (chavesMarcas.length === 0) return [];
        where.push(queryUtilities.clauseWhereOfKeys("", "R.MARCA", chavesMarcas));
    }
    if (filtros.cores && filtros.cores.length > 0) {
        var chavesCores = this._traduzirNomesParaChaves(filtros.cores, -1898190379 /* Cores */);
        if (chavesCores.length === 0) return [];
        where.push(queryUtilities.clauseWhereOfKeys("", "R.COR", chavesCores));
    }
    if (filtros.tamanhos && filtros.tamanhos.length > 0) {
        var chavesTamanhos = this._traduzirNomesParaChaves(filtros.tamanhos, -1897052082 /* Tamanhos */);
        if (chavesTamanhos.length === 0) return [];
        where.push(queryUtilities.clauseWhereOfKeys("", "R.TAMANHO", chavesTamanhos));
    }
    if (filtros.grupos && filtros.grupos.length > 0) {
        var chavesModelos = this._traduzirNomesParaChaves(filtros.grupos, -1898188409 /* Modelos */);
        if (chavesModelos.length === 0) return [];
        where.push(queryUtilities.clauseWhereOfKeys("", "R.MODELO", chavesModelos));
    }
    if (filtros.classes && filtros.classes.length > 0) {
        var chavesClasses = this._traduzirNomesParaChaves(filtros.classes, -2090000000 /* Classes do ERP */);
        if (chavesClasses.length === 0) return [];
        var classesString = chavesClasses.join(",");
        var arvoreDeClasses = keysUtilities.getChildrenFromClassesKeys(classesString);
        where.push(queryUtilities.clauseWhereOfKeys("", "R.CLASSE", arvoreDeClasses.split(",")));
    }

    if (filtros.referenciasFornecedor && Array.isArray(filtros.referenciasFornecedor) && filtros.referenciasFornecedor.length > 0) {
        joins += "LEFT JOIN CODIGO C ON C.MAE = R.CHAVE AND C.CLASSE = -1897054199 \n"; /* Referência do Fornecedor */
        var refsSQL = filtros.referenciasFornecedor.map(function (r) {
            return toSqlString(String(r));
        }).join(",");
        where.push("(R.REFFABRICA IN (" + refsSQL + ") OR C.CODIGO IN (" + refsSQL + "))");
    }

    if (filtros.textoBusca) {
        where.push("UPPER(R.NOME) LIKE UPPER(" + toSqlString('%' + String(filtros.textoBusca) + '%') + ")");
    }

    sql += joins + "WHERE " + where.join(" AND ");

    var dsResult = database.query(sql);

    var listaRetorno = [];
    var codigosParaPreco = [];
    var cacheLinhasResolvidas = {};
    var CHAVE_REVENDA = -1897000381; /* Produtos para Revenda */

    for (dsResult.first(); !dsResult.eof; dsResult.next()) {
        var recCod = dsResult.str('CODIGO');
        var classeRec = dsResult.num('CLASSE');
        var linhaNome = "";

        if (classeRec) {
            if (cacheLinhasResolvidas[classeRec] === undefined) {
                var atual = classeRec;
                var nomeEncontrado = "";
                while (atual) {
                    var dbk = DBKey.from(atual);
                    var mae = dbk.num('MAE');
                    if (mae === CHAVE_REVENDA) {
                        nomeEncontrado = dbk.str('NOME');
                        break;
                    }
                    if (!mae) {
                        nomeEncontrado = DBKey.from(classeRec).str('NOME');
                        break;
                    }
                    atual = mae;
                }
                cacheLinhasResolvidas[classeRec] = nomeEncontrado;
            }
            linhaNome = cacheLinhasResolvidas[classeRec];
        }

        var imagens = this._documentStore.getFilesInfo(dsResult.num('CHAVE'));
        var imagemPrincipal = null;
        for (var indiceImagem = 0; indiceImagem < imagens.length; indiceImagem++) {
            if (imagens[indiceImagem].main) {
                imagemPrincipal = imagens[indiceImagem];
                break;
            }
        }

        var itemResumido = {
            nome: dsResult.str('NOME'),
            codigo: recCod,
            linha: linhaNome,
            familia: DBKey.from(classeRec).str('NOME'),
            fornecedor: dsResult.num('FABRICANTE') ? DBKey.from(dsResult.num('FABRICANTE')).str('NOME') : "",
            comprador: "",
            urlImagem: imagemPrincipal ? imagemPrincipal.url : "",
            precoVigente: 0,
            precoSecundario: null
        };

        listaRetorno.push(itemResumido);

        if (filtros.estabelecimento) {
            codigosParaPreco.push({ codigo: recCod, estabelecimento: filtros.estabelecimento });
        }
    }

    if (filtros.estabelecimento && codigosParaPreco.length > 0) {
        try {
            var resultadoPrecos = this.consultaPreco(codigosParaPreco);
            if (resultadoPrecos && resultadoPrecos.sucesso) {
                var mapaPrecos = {};
                for (var i = 0; i < resultadoPrecos.produtos.length; i++) {
                    var prodPreco = resultadoPrecos.produtos[i];
                    mapaPrecos[prodPreco.codigo] = {
                        precoVigente: prodPreco.precoVigente,
                        precoSecundario: prodPreco.precoSecundario
                    };
                }

                for (var j = 0; j < listaRetorno.length; j++) {
                    var preco = mapaPrecos[listaRetorno[j].codigo];
                    if (preco !== undefined) {
                        listaRetorno[j].precoVigente = preco.precoVigente;
                        listaRetorno[j].precoSecundario = preco.precoSecundario;
                    }
                }
            }
        } catch (e) {
            throw new Error("Aviso: Falha ao carregar preços na pesquisa avançada: " + e.message);
        }
    }

    return listaRetorno;
};
