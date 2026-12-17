/*globals  IntegracaoService cpfCnpjValido formataCpfCnpj*/
__includeOnce(-1899925557); /* /inteq/library/validators.js */
__includeOnce(-1897005061); // /products/Erp Core/library/integracao/objects/IntegracaoService.ijs

var inherits = require('@nginstack/engine/lib/object/inherits');
var DBKey = require('@nginstack/engine/lib/dbkey/DBKey');
const dbCache = require('@nginstack/engine/context/dbCache');
const database = require('@nginstack/engine/context/database');
const classes = require('@nginstack/engine/context/classes');
var queryUtilities = require('@nginstack/engine/lib/database/QueryUtilities').getInstance();

/**
 * @constructor
 * @extends IntegracaoService
 */
function AcalClienteService() {
    IntegracaoService.call(this);

    // Caches Básicos de Endereçamento
    this._paises = classes.getCachedDataSet(-1899999717 /* Países */);
    this._ufs = classes.getCachedDataSet(-1899999722 /* Unidades da Federação */);
    this._localidades = classes.getCachedDataSet(-1897148037 /* Localidades */);
    this._zonasCidade = classes.getCachedDataSet(-1899927834 /* Zonas da Cidade */);
    this._sublocalidades = classes.getCachedDataSet(-1897131371 /* Sub Localidades */);
    this._tiposDeLogradouro = classes.getCachedDataSet(-1897131373 /* Tipos de Logradouros */);

    this._comportametosFiscais = classes.getCachedDataSet(-1899999169 /* Comportamentos Fiscais */);
    this._segmentos = classes.getCachedDataSet(-1896953464 /* Segmentos */);
    this._grausInstrucao = classes.getCachedDataSet(-2007658000 /* Graus de Instrução */);
    this._nacionalidades = classes.getCachedDataSet(-2007657000 /* Nacionalidades */);
    this._estadosCivis = classes.getCachedDataSet(-2007659000 /* Estados Civis */);
    this._profissoes = classes.getCachedDataSet(-1897054119 /* Profissões */);
    this._cargos = classes.getCachedDataSet(-2007669000 /* Cargos */);
    this._comprovacoesRenda = classes.getCachedDataSet(-1897054121 /* Comprovações de Renda */);
    this._tiposTrabalho = classes.getCachedDataSet(-1897054198 /* Tipos de Trabalho */);
    this._bancos = classes.getCachedDataSet(-1897148036 /* Bancos */);
    this._agencias = classes.getCachedDataSet(-1897053251 /* Agências de Bancos */);
    this._tiposConta = classes.getCachedDataSet(-1897048973 /* Tipos de Contas Bancárias */);
    this._motivosBloqueio = classes.getCachedDataSet(-1897131569 /* Motivos de Bloqueio */);
    this._entesGov = classes.getCachedDataSet(-1896945646 /* Tipo de Ente Governamental */);
    this._caracteristicas = classes.getCachedDataSet(-1896945177 /* Características Fiscais */);
    this._zonasRepresentante = classes.getCachedDataSet(-1899999604 /* Zonas de Representantes */);
    this._representantes = classes.getCachedDataSet(-1897050521 /* Vendedores */);
    this._identificacoesFiscais = classes.getCachedDataSet(-1896951998 /* NIF */);
}
inherits(AcalClienteService, IntegracaoService);

AcalClienteService.prototype.validaEFormataCGCCPF = function (cgccpf) {
    if (!cgccpf) throw new Error("CPF/CNPJ não informado.");
    if (!cpfCnpjValido(cgccpf)) throw new Error("CPF/CNPJ inválido.");
    return formataCpfCnpj(cgccpf);
};

AcalClienteService.prototype._limparCEP = function (cep) {
    if (!cep) return "";
    var cepStr = String(cep);
    var cepLimpo = "";
    for (var i = 0; i < cepStr.length; i++) {
        var caractere = cepStr.charAt(i);
        if (caractere >= '0' && caractere <= '9') cepLimpo += caractere;
    }
    return cepLimpo;
};

AcalClienteService.prototype._resolverChavePorNomeOuCodigo = function (dsCache, valor) {
    if (!valor) return null;
    var bkpIndex = dsCache.indexFieldNames;
    try {
        if (typeof valor === 'number' || !isNaN(Number(valor))) {
            if (dsCache.findKey(Number(valor))) return dsCache.num('CHAVE');
        }
        var valorStr = String(valor).trim().toUpperCase();
        if (dsCache.findField("NOME") > -1) {
            dsCache.indexFieldNames = "NOME";
            if (dsCache.find(valorStr)) return dsCache.num('CHAVE');
        }
        if (dsCache.findField("CODIGO") > -1) {
            dsCache.indexFieldNames = "CODIGO";
            if (dsCache.find(valorStr)) return dsCache.num('CHAVE');
        }
        return null;
    } finally {
        dsCache.indexFieldNames = bkpIndex;
    }
};

/**
 * Valida se a classe enviada pertence à hierarquia de Clientes (-2007889000).
 */
AcalClienteService.prototype._validarClasseCliente = function (classeEnviada) {
    if (!classeEnviada) return -2007889000;

    var chaveStr = this._resolverChavePorNomeOuCodigo(classes.getCachedDataSet(-2090000000 /* Classes */), classeEnviada);
    var chaveClasse = chaveStr ? Number(chaveStr) : null;

    if (!chaveClasse) throw new Error("Classe de cliente não encontrada: " + classeEnviada);

    if (!classes.isChildOf(chaveClasse, -2007889000)) {
        throw new Error("A classe informada (" + classeEnviada + ") não é válida, pois não é filha da classe Clientes (-2007889000).");
    }
    return chaveClasse;
};


/**
 * Tempo máximo, em milissegundos, para aguardar a seção crítica e a sincronização do
 * cache local no cadastro e na atualização de cliente.
 * @type {number}
 */
AcalClienteService.TEMPO_ESPERA_MS = 15000;

/**
 * Devolve somente os dígitos de um valor (CPF/CNPJ, CEP etc.).
 * @param {*} valor Valor de origem.
 * @returns {string} Apenas os dígitos de 0 a 9.
 * @private
 */
AcalClienteService.prototype._soDigitos = function (valor) {
    var texto = valor === null || valor === undefined ? "" : String(valor);
    var digitos = "";
    for (var i = 0; i < texto.length; i++) {
        var caractere = texto.charAt(i);
        if (caractere >= '0' && caractere <= '9') digitos += caractere;
    }
    return digitos;
};

/**
 * Sincroniza o cache local com o banco e aguarda o fim da sincronização.
 * O cache só é atualizado de tempos em tempos (30 s por padrão) e database.applyUpdates não
 * espera por ele: sem esta chamada, um cliente gravado segundos antes, por outra requisição ou
 * por outro servidor, não aparece em classes.getCachedDataSet.
 * @private
 */
AcalClienteService.prototype._sincronizarCache = function () {
    if (!dbCache.refresh(true, AcalClienteService.TEMPO_ESPERA_MS)) {
        throw new Error("Não foi possível sincronizar o cache local para validar o cliente. " +
            "Tente novamente em alguns segundos.");
    }
};

/**
 * Procura uma entidade pelo CPF/CNPJ em todas as Entidades (-2007900000), o mesmo escopo da
 * validação de duplicidade da tela (validaDuplicacaoCGCCPF da classe Entidades). Pesquisa o
 * documento formatado e, para cadastros antigos gravados sem máscara, somente os dígitos.
 * Quando houver mais de um registro, dá preferência ao que pertence à classe Clientes.
 * @param {string} documentoFormatado CPF/CNPJ já formatado por validaEFormataCGCCPF.
 * @param {number} [chaveIgnorar] Chave a desconsiderar (o próprio cliente, na atualização).
 * @returns {?{chave: number, codigo: string, nome: string, cgccpf: string, classe: number,
 *     nomeClasse: string, ehCliente: boolean}} Entidade encontrada ou null.
 * @private
 */
AcalClienteService.prototype._localizarEntidadePorDocumento = function (documentoFormatado, chaveIgnorar) {
    var dsEntidades = classes.getCachedDataSet(-2007900000 /* Entidades */);
    var estado = dsEntidades.backupState();
    var primeiraOutraClasse = null;

    try {
        dsEntidades.indexFieldNames = "CGCCPF";
        var formas = [documentoFormatado, this._soDigitos(documentoFormatado)];

        for (var i = 0; i < formas.length; i++) {
            if (!formas[i] || !dsEntidades.find(formas[i])) continue;

            while (!dsEntidades.eof && dsEntidades.str("CGCCPF") === formas[i]) {
                var chave = dsEntidades.num("CHAVE");
                if (chave !== chaveIgnorar) {
                    var classe = dsEntidades.num("CLASSE");
                    var encontrada = {
                        chave: chave,
                        codigo: dsEntidades.str("CODIGO"),
                        nome: dsEntidades.str("NOME"),
                        cgccpf: dsEntidades.str("CGCCPF"),
                        classe: classe,
                        nomeClasse: classe ? DBKey.from(classe).str("NOME") : "",
                        ehCliente: classe ? classes.isChildOf(classe, -2007889000 /* Clientes */) : false
                    };
                    if (encontrada.ehCliente) return encontrada;
                    if (!primeiraOutraClasse) primeiraOutraClasse = encontrada;
                }
                dsEntidades.next();
            }
        }
        return primeiraOutraClasse;
    } finally {
        dsEntidades.restoreState(estado);
    }
};

/**
 * Garante que o código não está em uso por outra entidade. Usa o mesmo escopo da tela
 * (verificaDuplicacaoDeCodigo em Entidades), já que a gravação por database.applyUpdates não
 * dispara os eventos do modelo da classe.
 * @param {string|number} codigo Código pretendido.
 * @param {number} [chaveAtual] Chave do próprio registro, quando for uma atualização.
 * @private
 */
AcalClienteService.prototype._validarCodigoDisponivel = function (codigo, chaveAtual) {
    if (codigo === undefined || codigo === null || String(codigo).trim() === "") return;

    var codigoGravado = String(codigo).substring(0, 50);
    var dsEntidades = classes.getCachedDataSet(-2007900000 /* Entidades */);
    var estado = dsEntidades.backupState();

    try {
        dsEntidades.indexFieldNames = "CODIGO";
        if (!dsEntidades.find(codigoGravado)) return;

        while (!dsEntidades.eof && dsEntidades.str("CODIGO") === codigoGravado) {
            if (dsEntidades.num("CHAVE") !== chaveAtual) {
                throw new Error("Já existe uma entidade com o código " + codigoGravado +
                    " (chave " + dsEntidades.num("CHAVE") + ", nome " + dsEntidades.str("NOME") + ").");
            }
            dsEntidades.next();
        }
    } finally {
        dsEntidades.restoreState(estado);
    }
};

/**
 * Procura uma entidade pelo código em todas as Entidades (-2007900000).
 * @param {string|number} codigo Código pesquisado.
 * @returns {?{chave: number, codigo: string, nome: string, cgccpf: string, classe: number,
 *     nomeClasse: string, ehCliente: boolean}} Entidade encontrada ou null.
 * @private
 */
AcalClienteService.prototype._localizarEntidadePorCodigo = function (codigo) {
    if (codigo === undefined || codigo === null || String(codigo).trim() === "") return null;

    var dsEntidades = classes.getCachedDataSet(-2007900000 /* Entidades */);
    var estado = dsEntidades.backupState();
    try {
        dsEntidades.indexFieldNames = "CODIGO";
        if (!dsEntidades.find(String(codigo).substring(0, 50))) return null;

        var classe = dsEntidades.num("CLASSE");
        return {
            chave: dsEntidades.num("CHAVE"),
            codigo: dsEntidades.str("CODIGO"),
            nome: dsEntidades.str("NOME"),
            cgccpf: dsEntidades.str("CGCCPF"),
            classe: classe,
            nomeClasse: classe ? DBKey.from(classe).str("NOME") : "",
            ehCliente: classe ? classes.isChildOf(classe, -2007889000 /* Clientes */) : false
        };
    } finally {
        dsEntidades.restoreState(estado);
    }
};

/**
 * Indica se a entidade é um cadastro provisório "Não obtido", criado pela integração de
 * pedidos (AppAcalPedidoService._gravaCadastroClienteNaoObtidoOnLine) quando o pedido chega
 * antes do cadastro do cliente.
 * @param {{nome: string}} entidade Entidade localizada.
 * @returns {boolean} true se for um cadastro provisório.
 * @private
 */
AcalClienteService.prototype._ehCadastroProvisorio = function (entidade) {
    return !!entidade && String(entidade.nome || "").toUpperCase().indexOf("O OBTIDO") > -1;
};

/**
 * Classes de pessoas internas que a integração aceita como cliente: o consultor que compra para si
 * mesmo foi cadastrado como cliente ("C" + código do Gemco) e depois passado para Vendedores ou Funcionários.
 * @type {number[]}
 */
AcalClienteService.CLASSES_INTERNAS_ACEITAS_COMO_CLIENTE = [
    -1897050521, /* Vendedores */
    -2007886900  /* Funcionários */
];

/**
 * Prefixo do código dos clientes que chegam do Gemco pela integração ("C" + CODCLI).
 * @type {string}
 */
AcalClienteService.PREFIXO_CODIGO_CLIENTE_INTEGRACAO = "C";

/**
 * Indica se a classe é Vendedores ou Funcionários (ou filha delas).
 * @param {number} classe Classe da entidade.
 * @returns {boolean}
 * @private
 */
AcalClienteService.prototype._ehPessoaInternaAceitaComoCliente = function (classe) {
    if (!classe) {
        return false;
    }
    return AcalClienteService.CLASSES_INTERNAS_ACEITAS_COMO_CLIENTE.some(function (classeInterna) {
        return classes.isChildOf(classe, classeInterna);
    });
};

/**
 * Código sem espaços nas pontas e em maiúsculas; vazio quando não informado.
 * @param {*} codigo Código de origem.
 * @returns {string}
 * @private
 */
AcalClienteService.prototype._codigoNormalizado = function (codigo) {
    if (codigo === null || codigo === undefined) {
        return "";
    }
    return String(codigo).trim().toUpperCase();
};

/**
 * Indica se o código segue o padrão dos clientes da integração: o prefixo seguido só de dígitos.
 * @param {*} codigo Código da entidade.
 * @returns {boolean}
 * @private
 */
AcalClienteService.prototype._ehCodigoDeClienteDaIntegracao = function (codigo) {
    var prefixo = AcalClienteService.PREFIXO_CODIGO_CLIENTE_INTEGRACAO;
    var texto = this._codigoNormalizado(codigo);
    if (texto.length <= prefixo.length || texto.substring(0, prefixo.length) !== prefixo) {
        return false;
    }
    var numero = texto.substring(prefixo.length);
    return this._soDigitos(numero) === numero;
};

/**
 * Compara o código cadastrado com o enviado, sem diferenciar maiúsculas e espaços nas pontas.
 * @param {*} codigoCadastrado Código da entidade encontrada.
 * @param {*} codigoEnviado Código recebido no payload.
 * @returns {boolean} false quando o código cadastrado estiver vazio.
 * @private
 */
AcalClienteService.prototype._mesmoCodigo = function (codigoCadastrado, codigoEnviado) {
    var cadastrado = this._codigoNormalizado(codigoCadastrado);
    return cadastrado !== "" && cadastrado === this._codigoNormalizado(codigoEnviado);
};

AcalClienteService.prototype._processarEnderecoVincula = function (dsVincula, dsEntidade, endereco, classeVincula, isPrincipal) {

    var self = this;
    dsVincula.append();
    dsVincula.entidade = dsEntidade.chave;
    dsVincula.classe = classeVincula;

    if (endereco.cep) dsVincula.cep = this._limparCEP(endereco.cep);

    var endVinculaDiretos = [
        { campoPayload: 'logradouro', campoBanco: 'logradouro', maxLen: 100 },
        { campoPayload: 'numero', campoBanco: 'numero', maxLen: 20 },
        { campoPayload: 'complemento', campoBanco: 'complemento', maxLen: 50 }
    ];

    endVinculaDiretos.forEach(function (mapa) {
        if (endereco[mapa.campoPayload] !== undefined && endereco[mapa.campoPayload] !== null) {
            dsVincula.setField(mapa.campoBanco, String(endereco[mapa.campoPayload]).substring(0, mapa.maxLen));
        }
    });

    if (isPrincipal) {
        dsVincula.tipologradouro = dsEntidade.tipologradouro;
        dsVincula.uf = dsEntidade.uf;
        dsVincula.localidade = dsEntidade.localidade;
        dsVincula.sublocalidade = dsEntidade.sublocalidade;
        dsVincula.entrega = 'T';
        dsVincula.cobranca = 'T';
    } else {
        var chavesAdicionais = [
            { campoPayload: 'pais', campoBanco: 'pais', cache: this._paises },
            { campoPayload: 'uf', campoBanco: 'uf', cache: this._ufs },
            { campoPayload: 'cidade', campoBanco: 'localidade', cache: this._localidades },
            { campoPayload: 'bairro', campoBanco: 'sublocalidade', cache: this._sublocalidades }
        ];

        chavesAdicionais.forEach(function (mapa) {
            if (endereco[mapa.campoPayload]) {
                dsVincula.setField(mapa.campoBanco, self._resolverChavePorNomeOuCodigo(mapa.cache, endereco[mapa.campoPayload]));
            }
        });
        dsVincula.tipologradouro = this._resolverChavePorNomeOuCodigo(this._tiposDeLogradouro, endereco.tipoLogradouro);
        dsVincula.entrega = endereco.entrega ? 'T' : '';
        dsVincula.cobranca = endereco.cobranca ? 'T' : '';
    }
    dsVincula.post();
};



AcalClienteService.prototype._alterarEnderecoVincula = function (dsVincula, dsEntidade, endereco, classeVincula, isPrincipal) {


    var self = this;
    dsVincula.edit();
    dsVincula.entidade = dsEntidade.chave;
    dsVincula.classe = classeVincula;

    if (endereco.cep) dsVincula.cep = this._limparCEP(endereco.cep);

    var endVinculaDiretos = [
        { campoPayload: 'logradouro', campoBanco: 'logradouro', maxLen: 100 },
        { campoPayload: 'numero', campoBanco: 'numero', maxLen: 20 },
        { campoPayload: 'complemento', campoBanco: 'complemento', maxLen: 50 }
    ];

    endVinculaDiretos.forEach(function (mapa) {
        if (endereco[mapa.campoPayload] !== undefined && endereco[mapa.campoPayload] !== null) {
            dsVincula.setField(mapa.campoBanco, String(endereco[mapa.campoPayload]).substring(0, mapa.maxLen));
        }
    });

    if (isPrincipal) {
        dsVincula.tipologradouro = dsEntidade.tipologradouro;
        dsVincula.uf = dsEntidade.uf;
        dsVincula.localidade = dsEntidade.localidade;
        dsVincula.sublocalidade = dsEntidade.sublocalidade;
        dsVincula.entrega = 'T';
        dsVincula.cobranca = 'T';
    } else {
        var chavesAdicionais = [
            { campoPayload: 'pais', campoBanco: 'pais', cache: this._paises },
            { campoPayload: 'uf', campoBanco: 'uf', cache: this._ufs },
            { campoPayload: 'cidade', campoBanco: 'localidade', cache: this._localidades },
            { campoPayload: 'bairro', campoBanco: 'sublocalidade', cache: this._sublocalidades }
        ];

        chavesAdicionais.forEach(function (mapa) {
            if (endereco[mapa.campoPayload]) {
                dsVincula.setField(mapa.campoBanco, self._resolverChavePorNomeOuCodigo(mapa.cache, endereco[mapa.campoPayload]));
            }
        });
        dsVincula.tipologradouro = this._resolverChavePorNomeOuCodigo(this._tiposDeLogradouro, endereco.tipoLogradouro);
        dsVincula.entrega = endereco.entrega ? 'T' : '';
        dsVincula.cobranca = endereco.cobranca ? 'T' : '';
    }
    dsVincula.post();
};

/**
 * Função de Mapeamento Central (Usada no Insert e no Edit)
 * Preenche o dsCliente com base no payload JSON enviado
 */
// eslint-disable-next-line no-unused-vars
AcalClienteService.prototype._mapearCamposDoPayload = function (dsCliente, dados, ignorarUndefined) {
    var self = this;

    // 1. Campos Textuais e Numéricos (Diretos)
    var camposDiretos = [
        { p: 'nome', b: 'nome', len: 100 }, { p: 'codigo', b: 'codigo', len: 50 },
        { p: 'razaoSocial', b: 'apelido', len: 100 }, { p: 'inscEstadual', b: 'inscrestad', len: 30 },
        { p: 'inscMunicipal', b: 'inscrmunic', len: 30 }, { p: 'fone', b: 'fone', len: 30 },
        { p: 'celular', b: 'celular', len: 30 }, { p: 'email', b: 'email', len: 100 },
        { p: 'emailAlternativo', b: 'emailalternativo', len: 100 }, { p: 'emailBoleto', b: 'emailboleto', len: 100 },
        { p: 'homepage', b: 'homepage', len: 100 }, { p: 'contatoComercial', b: 'contatocom', len: 60 },
        { p: 'contatoFinanceiro', b: 'contatofin', len: 60 }, { p: 'rg', b: 'rg', len: 20 },
        { p: 'emissorRg', b: 'rgemissor', len: 10 }, { p: 'cartProfis', b: 'cartprofis', len: 20 },
        { p: 'chapa', b: 'chapa', len: 25 }, { p: 'cnh', b: 'cnh', len: 20 },
        { p: 'categHabilit', b: 'cnhcategoria', len: 50 }, { p: 'passaporte', b: 'passaporte', len: 20 },
        { p: 'nometrab', b: 'nometrab', len: 40 }, { p: 'iniciotrab', b: 'iniciotrab', len: 10 }, // Formato XaYm
        { p: 'logradourotrab', b: 'logradourotrab', len: 60 }, { p: 'numerotrab', b: 'numerotrab', len: 10 },
        { p: 'complementotrab', b: 'complementotrab', len: 50 }, { p: 'pontorefertrab', b: 'pontorefertrab', len: 60 },
        { p: 'fonetrab', b: 'fonetrab', len: 30 }, { p: 'fax', b: 'fax', len: 30 },
        { p: 'rendatrab', b: 'rendatrab', len: 0 /*Number*/ }, { p: 'outrasRendas', b: 'outrasrendas', len: 0 },
        { p: 'origemOutrasRendas', b: 'origemoutrasrendas', len: 40 }, { p: 'compromRenda', b: 'compromrenda', len: 0 },
        { p: 'contaBanco', b: 'contabanco', len: 40 }, { p: 'conta', b: 'conta', len: 15 },
        { p: 'nomeConjuge', b: 'nomeconj', len: 40 }, { p: 'nomeTrabConjuge', b: 'nometrabconj', len: 40 },
        { p: 'foneTrabConjuge', b: 'fonetrabconj', len: 30 }, { p: 'rendaConjuge', b: 'rendaconjuge', len: 0 },
        { p: 'logradouroCobran', b: 'logradourocobran', len: 60 }, { p: 'numeroCobran', b: 'numerocobran', len: 10 },
        { p: 'complementoCobran', b: 'complementocobran', len: 50 }, { p: 'pontoReferCobran', b: 'pontorefercobran', len: 60 },
        { p: 'capitalSocial', b: 'capitalsocial', len: 0 }, { p: 'dependentesIr', b: 'dependentesir', len: 0 },
        { p: 'suframa', b: 'suframa', len: 50 }, { p: 'obsSuframa', b: 'obssuframa', len: 250 },
        { p: 'nifBeneficiario', b: 'nifbenef', len: 30 }, { p: 'observacao', b: 'observacao', len: 250 },
        { p: 'nomePai', b: 'nomepai', len: 40 }, { p: 'nomeMae', b: 'nomemae', len: 40 },
        { p: 'sexo', b: 'sexo', len: 1 } // Esperado 'M' ou 'F'
    ];

    camposDiretos.forEach(function (m) {
        if (dados[m.p] !== undefined) {
            var val = dados[m.p];
            if (val === null || val === "") dsCliente.setField(m.b, null);
            else dsCliente.setField(m.b, m.len > 0 ? String(val).substring(0, m.len) : Number(val));
        }
    });

    var camposData = [
        { p: 'emissaoRg', b: 'rgemissao' }, { p: 'emissaoCartProfis', b: 'ctpemissao' },
        { p: 'nascimento', b: 'nascimento' }, { p: 'aniversario', b: 'aniversario' },
        { p: 'falecimento', b: 'falecimento' }, { p: 'admissao', b: 'admissao' },
        { p: 'limiteCredIni', b: 'limitecredini' }, { p: 'nascimentoConjuge', b: 'nascimentoconj' },
        { p: 'validadeSuframa', b: 'validadesuframa' }, { p: 'dataDocRendaTrab', b: 'emissaocomprovrentra' },
        { p: 'dataDocOutraRenda', b: 'emissaocomprovoutren' }
    ];

    camposData.forEach(function (m) {
        if (dados[m.p] !== undefined) {
            var val = dados[m.p];
            dsCliente.setField(m.b, val ? new Date(val) : null);
        }
    });

    // 3. Campos Booleanos
    var camposBooleanos = [
        { p: 'autorizaEmail', b: 'autorizaemail' }, { p: 'autorizaEmailAlter', b: 'autorizaemailalternativo' },
        { p: 'pagGuia', b: 'pagguia' }, { p: 'tributaInssRur', b: 'tributainsssobfolhapag' }
    ];

    camposBooleanos.forEach(function (m) {
        if (dados[m.p] !== undefined) {
            dsCliente.setField(m.b, dados[m.p] ? 'T' : '');
        }
    });

    // 4. Campos Estrangeiros (Lookups)
    var chavesResolvidas = [
        { p: 'matrizGrupo', b: 'grupo', cache: classes.getCachedDataSet(-2007889000) },
        { p: 'grauInstrucao', b: 'grauinstru', cache: self._grausInstrucao },
        { p: 'naturalidade', b: 'naturalidade', cache: self._localidades },
        { p: 'nacionalidade', b: 'nacionalid', cache: self._nacionalidades },
        { p: 'segmento', b: 'segmento', cache: self._segmentos },
        { p: 'estadoCivil', b: 'estadcivil', cache: self._estadosCivis },
        { p: 'profissao', b: 'profissao', cache: self._profissoes },
        { p: 'cargo', b: 'cargo', cache: self._cargos },
        { p: 'comprovRendaTrab', b: 'comprovrendatrab', cache: self._comprovacoesRenda },
        { p: 'comprovOutraRenda', b: 'comprovoutrasrendas', cache: self._comprovacoesRenda },
        { p: 'banco', b: 'banco', cache: self._bancos },
        { p: 'agencia', b: 'agencia', cache: self._agencias },
        { p: 'tipoConta', b: 'tipoconta', cache: self._tiposConta },
        { p: 'motivoBloqueio', b: 'motivobloqueio', cache: self._motivosBloqueio },
        { p: 'profissaoConjuge', b: 'profissaoconj', cache: self._profissoes },
        { p: 'cargoConjuge', b: 'cargoconj', cache: self._cargos },
        { p: 'compFiscal', b: 'comportfis', cache: self._comportametosFiscais },
        { p: 'tipoEnteGov', b: 'tpentegov', cache: self._entesGov },
        { p: 'caracteristicaFiscal', b: 'caracteristica', cache: self._caracteristicas },
        { p: 'zonaRepresentante', b: 'zona', cache: self._zonasRepresentante },
        { p: 'vendedor', b: 'representa', cache: self._representantes },
        { p: 'tipoIdFiscal', b: 'indnif', cache: self._identificacoesFiscais },
        { p: 'tipoTrab', b: 'tipotrab', cache: self._tiposTrabalho },
        // Endereços Isolados (Cobrança/Trabalho)
        { p: 'ufTrab', b: 'uftrab', cache: self._ufs },
        { p: 'cidadeTrab', b: 'localidadetrab', cache: self._localidades },
        { p: 'bairroTrab', b: 'sublocalidadetrab', cache: self._sublocalidades },
        { p: 'tipoLogradouroTrab', b: 'tipologradourotrab', cache: self._tiposDeLogradouro },
        { p: 'ufCobran', b: 'ufcobran', cache: self._ufs },
        { p: 'cidadeCobran', b: 'localidadecobran', cache: self._localidades },
        { p: 'bairroCobran', b: 'sublocalidadecobran', cache: self._sublocalidades },
        { p: 'tipoLogradouroCobran', b: 'tipologradourocobran', cache: self._tiposDeLogradouro }
    ];

    chavesResolvidas.forEach(function (m) {
        if (dados[m.p] !== undefined) {
            var val = dados[m.p];
            dsCliente.setField(m.b, val ? self._resolverChavePorNomeOuCodigo(m.cache, val) : null);
        }
    });

    // 5. Endereço Principal (Campos Mapeados na Entidade)
    if (dados.enderecoPrincipal) {
        var endP = dados.enderecoPrincipal;
        if (endP.cep !== undefined) dsCliente.cep = self._limparCEP(endP.cep);
        if (endP.logradouro !== undefined) dsCliente.logradouro = endP.logradouro ? String(endP.logradouro).substring(0, 100) : null;
        if (endP.numero !== undefined) dsCliente.numero = endP.numero ? String(endP.numero).substring(0, 20) : null;
        if (endP.complemento !== undefined) dsCliente.complemento = endP.complemento ? String(endP.complemento).substring(0, 50) : null;
        if (endP.pontoRefer !== undefined) dsCliente.pontorefer = endP.pontoRefer ? String(endP.pontoRefer).substring(0, 100) : null;

        var endLookups = [
            { p: 'pais', b: 'pais', cache: self._paises },
            { p: 'uf', b: 'uf', cache: self._ufs },
            { p: 'cidade', b: 'localidade', cache: self._localidades },
            { p: 'bairro', b: 'sublocalidade', cache: self._sublocalidades },
            { p: 'tipoLogradouro', b: 'tipologradouro', cache: self._tiposDeLogradouro },
            { p: 'zona', b: 'zonacidade', cache: self._zonasCidade }
        ];

        endLookups.forEach(function (m) {
            if (endP[m.p] !== undefined) {
                dsCliente.setField(m.b, endP[m.p] ? self._resolverChavePorNomeOuCodigo(m.cache, endP[m.p]) : null);
            }
        });
    }
};

/**
 * CADASTRO DE CLIENTE (POST)
 * Se o CPF/CNPJ já existir em um cliente, atualiza esse cliente (pela chave dele) em vez de
 * criar outro. Se existir em outra classe de Entidades, recusa, como faz a tela; a exceção é o
 * vendedor/funcionário com o mesmo código enviado (consultor que compra para si mesmo), que é
 * devolvido como existente sem nenhuma alteração.
 * Se o código pertencer a um cadastro provisório "Não obtido" (criado pela integração de
 * pedidos), completa esse cadastro em vez de recusar o código.
 * As chamadas do mesmo documento são serializadas neste servidor e o cache local é
 * sincronizado antes da pesquisa, para que reenvios e chamadas simultâneas não dupliquem o cliente.
 * @param {Object} dados Payload do cliente.
 * @returns {{chave: number, versao: number, codigo: string, existente: boolean,
 *     provisorioCompletado: boolean}} Cliente gravado.
 */
AcalClienteService.prototype.cadastrarCliente = function (dados) {
    if (!dados || !dados.cpfcnpj || !dados.nome) {
        throw new Error("Os campos 'cpfcnpj' e 'nome' são obrigatórios para cadastro.");
    }

    var documentoFormatado = this.validaEFormataCGCCPF(dados.cpfcnpj);

    var SecaoCritica = require('@nginstack/engine/lib/sync/CriticalSection');
    var secao = new SecaoCritica("AcalClienteService.cadastrarCliente." + this._soDigitos(documentoFormatado));
    secao.enter(AcalClienteService.TEMPO_ESPERA_MS);
    try {
        this._sincronizarCache();

        // 1. Já existe alguém com esse CPF/CNPJ?
        var existente = this._localizarEntidadePorDocumento(documentoFormatado);
        if (existente) {
            if (!existente.ehCliente) {
                // Consultor/funcionário que compra para si mesmo: é o mesmo cadastro (mesmo CPF e mesmo
                // código "C" + cliente do Gemco). Não altera nada nele e devolve como existente.
                if (this._ehPessoaInternaAceitaComoCliente(existente.classe) &&
                        this._mesmoCodigo(existente.codigo, dados.codigo)) {
                    return {
                        chave: existente.chave,
                        versao: DBKey.from(existente.chave).num("VERSAO"),
                        codigo: existente.codigo,
                        existente: true,
                        provisorioCompletado: false
                    };
                }
                throw new Error("O CPF/CNPJ " + documentoFormatado + " já está cadastrado na classe " +
                    existente.nomeClasse + " (chave " + existente.chave + ", código " + existente.codigo +
                    ", nome " + existente.nome + "). Verifique o cadastro antes de enviar o cliente.");
            }

            // Atualiza o cliente achado pelo documento, pela CHAVE dele. O código que já existe é
            // mantido: o payload não pode renomear o cliente nem apontar a atualização para outro.
            var dadosAtualizacao = {};
            Object.keys(dados).forEach(function (campo) {
                dadosAtualizacao[campo] = dados[campo];
            });
            if (existente.codigo) {
                delete dadosAtualizacao.codigo;
            }

            var atualizado = this._atualizarClientePorChave(existente.chave, dadosAtualizacao);
            return {
                chave: atualizado.chave,
                versao: atualizado.versao,
                codigo: existente.codigo || String(dados.codigo || ""),
                existente: true,
                provisorioCompletado: this._ehCadastroProvisorio(existente)
            };
        }

        // 2. O código já está em uso? Se for um provisório "Não obtido" sem CPF/CNPJ (ou com o
        //    mesmo), completa esse cadastro; qualquer outro caso é conflito de código.
        var porCodigo = this._localizarEntidadePorCodigo(dados.codigo);
        if (porCodigo) {
            var semDocumentoOuMesmo = !porCodigo.cgccpf ||
                this._soDigitos(porCodigo.cgccpf) === this._soDigitos(documentoFormatado);

            if (porCodigo.ehCliente && this._ehCadastroProvisorio(porCodigo) && semDocumentoOuMesmo) {
                var completado = this._atualizarClientePorChave(porCodigo.chave, dados);
                return {
                    chave: completado.chave,
                    versao: completado.versao,
                    codigo: porCodigo.codigo,
                    existente: true,
                    provisorioCompletado: true
                };
            }

            throw new Error("Já existe uma entidade com o código " + porCodigo.codigo + " (chave " +
                porCodigo.chave + ", nome " + porCodigo.nome + ", CPF/CNPJ " + (porCodigo.cgccpf || "-") +
                ", classe " + porCodigo.nomeClasse + ").");
        }

        // 3. Cliente novo
        var self = this;
        var datasetsParaGravar = [];

        var dsCliente = dbCache.newTableStructure("ENTIDADE");
        dsCliente.insertWithKey = true;
        dsCliente.append();

        dsCliente.classe = this._validarClasseCliente(dados.classe);
        dsCliente.cgccpf = documentoFormatado;
        dsCliente.cadastrador = session.userKey.entidade;
        dsCliente.cadastro = new Date();

        this._mapearCamposDoPayload(dsCliente, dados, false);

        dsCliente.post();
        datasetsParaGravar.push(dsCliente);

        // Endereços Grid (VINCULA). O cliente é novo, então não há endereço anterior a alterar.
        var temEnderecoPrincipal = dados.enderecoPrincipal != null;
        var temEnderecosAdicionais = Array.isArray(dados.enderecosAdicionais) && dados.enderecosAdicionais.length > 0;

        if (temEnderecoPrincipal || temEnderecosAdicionais) {
            var dsVincula = dbCache.newTableStructure("VINCULA");
            dsVincula.insertWithKey = true;

            if (temEnderecoPrincipal) {
                this._processarEnderecoVincula(dsVincula, dsCliente, dados.enderecoPrincipal, -1897047821 /* Principal */, true);
            }
            if (temEnderecosAdicionais) {
                dados.enderecosAdicionais.forEach(function (endA) {
                    self._processarEnderecoVincula(dsVincula, dsCliente, endA, -1897047818 /* Outros */, false);
                });
            }
            datasetsParaGravar.push(dsVincula);
        }

        var versao = database.applyUpdates(datasetsParaGravar);
        if (!versao) {
            throw new Error("Falha interna ao tentar cadastrar o Cliente.");
        }

        return {
            chave: dsCliente.chave,
            versao: versao,
            codigo: dsCliente.str("CODIGO"),
            existente: false,
            provisorioCompletado: false
        };
    } finally {
        secao.leave();
    }
};

/**
 * ATUALIZAÇÃO DE CLIENTE (PATCH/PUT)
 * Localiza o cliente pelo código e atualiza os campos enviados no payload.
 * @param {Object} dados Payload com os dados a atualizar; dados.codigo identifica o cliente.
 * @returns {{chave: number, versao: number}} Chave e versão gravadas.
 */
AcalClienteService.prototype.atualizarCliente = function (dados) {
    if (!dados || !dados.codigo) {
        throw new Error("O campo 'codigo' é obrigatório para a atualização do cliente.");
    }

    var codigo = String(dados.codigo);
    var clienteChave = this._chaveDoClientePorCodigo(codigo);
    if (!clienteChave) {
        // Pode ter sido cadastrado há poucos segundos e o cache ainda não ter recebido.
        this._sincronizarCache();
        clienteChave = this._chaveDoClientePorCodigo(codigo);
    }
    if (!clienteChave) {
        throw new Error("Cliente não encontrado com o código: " + codigo);
    }

    return this._atualizarClientePorChave(clienteChave, dados);
};

/**
 * Chave do cliente (classe Clientes e filhas) pelo código, lida do cache.
 * @param {string} codigo Código do cliente.
 * @returns {?number} Chave do cliente ou null se não houver.
 * @private
 */
AcalClienteService.prototype._chaveDoClientePorCodigo = function (codigo) {
    var dsCache = classes.getCachedDataSet(-2007889000 /* Clientes */);
    var estado = dsCache.backupState();
    try {
        dsCache.indexFieldNames = "CODIGO";
        return dsCache.find(codigo) ? dsCache.num("CHAVE") : null;
    } finally {
        dsCache.restoreState(estado);
    }
};

/**
 * Atualiza o cliente da chave informada com os campos do payload (PATCH: o que não vier no
 * payload fica como está). Recusa CPF/CNPJ ou código que já pertençam a outra entidade.
 * @param {number} clienteChave Chave do cliente em ENTIDADE.
 * @param {Object} dados Payload com os dados a atualizar.
 * @returns {{chave: number, versao: number}} Chave e versão gravadas.
 * @private
 */
AcalClienteService.prototype._atualizarClientePorChave = function (clienteChave, dados) {
    var self = this;
    var datasetsParaGravar = [];

    var dsCliente = database.query("SELECT * FROM ENTIDADE WHERE CHAVE = " + Number(clienteChave));
    if (dsCliente.isEmpty) {
        throw new Error("Erro interno: Cliente não encontrado na base transacional.");
    }

    if (dados.cpfcnpj) {
        var novoDocumento = this.validaEFormataCGCCPF(dados.cpfcnpj);
        if (novoDocumento !== dsCliente.str("CGCCPF")) {
            var outraEntidade = this._localizarEntidadePorDocumento(novoDocumento, dsCliente.num("CHAVE"));
            if (outraEntidade) {
                throw new Error("O CPF/CNPJ " + novoDocumento + " já pertence a outra entidade: chave " +
                    outraEntidade.chave + ", código " + outraEntidade.codigo + ", classe " + outraEntidade.nomeClasse + ".");
            }
        }
    }
    if (dados.codigo !== undefined && dados.codigo !== null && String(dados.codigo) !== dsCliente.str("CODIGO")) {
        this._validarCodigoDisponivel(dados.codigo, dsCliente.num("CHAVE"));
    }

    dsCliente.edit();

    if (dados.cpfcnpj) {
        dsCliente.cgccpf = this.validaEFormataCGCCPF(dados.cpfcnpj);
    }
    if (dados.classe) {
        dsCliente.classe = this._validarClasseCliente(dados.classe);
    }

    // Mapeia o Payload (Ignorando Undefined -> PATCH)
    this._mapearCamposDoPayload(dsCliente, dados, true);

    dsCliente.post();
    datasetsParaGravar.push(dsCliente);

    // Endereços Grid (VINCULA)
    var temEnderecoPrincipal = dados.enderecoPrincipal != null;
    var temEnderecosAdicionais = Array.isArray(dados.enderecosAdicionais) && dados.enderecosAdicionais.length > 0;

    if (temEnderecoPrincipal || temEnderecosAdicionais) {
        var dsVincula = dbCache.newTableStructure("VINCULA");
        dsVincula.insertWithKey = true;

        var editEnderecoPrincipal = database.query("SELECT * FROM VINCULA WHERE CLASSE=-1897047821 and ENTIDADE = " + dsCliente.chave);

        if (temEnderecoPrincipal) {
            if (editEnderecoPrincipal && !editEnderecoPrincipal.isEmpty) {
                this._alterarEnderecoVincula(editEnderecoPrincipal, dsCliente, dados.enderecoPrincipal, -1897047821 /* Principal */, true);
            } else {
                this._processarEnderecoVincula(dsVincula, dsCliente, dados.enderecoPrincipal, -1897047821 /* Principal */, true);
            }
        }
        if (temEnderecosAdicionais) {
            dados.enderecosAdicionais.forEach(function (endA) {
                self.editEnderecoAdcional = database.query("SELECT * FROM VINCULA WHERE CLASSE=-1897047818 and CEP='" + endA.cep + "' and numero='" + endA.numero + "' and ENTIDADE=" + dsCliente.chave);
                if (self.editEnderecoAdcional && !self.editEnderecoAdcional.isEmpty) {
                    self._alterarEnderecoVincula(self.editEnderecoAdcional, dsCliente, endA, -1897047818 /* Outros */, false);
                } else {
                    self._processarEnderecoVincula(dsVincula, dsCliente, endA, -1897047818 /* Outros */, false);
                }
            });
        }
        if (editEnderecoPrincipal && !editEnderecoPrincipal.isEmpty) {
            datasetsParaGravar.push(editEnderecoPrincipal);
        }
        if (self.editEnderecoAdcional && !self.editEnderecoAdcional.isEmpty) {
            datasetsParaGravar.push(self.editEnderecoAdcional);
        }
        datasetsParaGravar.push(dsVincula);
    }

    var versao = database.applyUpdates(datasetsParaGravar);

    if (versao) {
        return { chave: dsCliente.chave, versao: versao };
    } else {
        throw new Error("Falha interna ao tentar atualizar o Cliente.");
    }
};

/**
 * CONSULTA DE CLIENTE (GET)
 * Procura o CPF/CNPJ na classe Clientes. Se não achar, aceita o consultor/funcionário que compra para
 * si mesmo: cadastro em Vendedores/Funcionários com código de cliente da integração ("C" + código do Gemco).
 * @param {string} cpfCnpj CPF/CNPJ com ou sem máscara.
 * @returns {Object[]} Dados do cadastro encontrado.
 */
AcalClienteService.prototype.consultarCliente = function (cpfCnpj) {
    var documentoLimpo = this.validaEFormataCGCCPF(cpfCnpj);
    var dsClientes = classes.getCachedDataSet(-2007889000 /* Clientes */);
    var estadoClientes = dsClientes.backupState();
    var dsInternos = null;
    var estadoInternos = null;

    try {
        var dsCliente = dsClientes;
        dsClientes.indexFieldNames = "CGCCPF";
        if (!dsClientes.find(documentoLimpo)) {
            // Consultor/funcionário que compra para si mesmo: só o cadastro que veio da integração
            // ("C" + código do Gemco) e depois foi passado para Vendedores/Funcionários.
            var pessoaInterna = this._localizarEntidadePorDocumento(documentoLimpo);
            if (!pessoaInterna || !this._ehPessoaInternaAceitaComoCliente(pessoaInterna.classe) ||
                    !this._ehCodigoDeClienteDaIntegracao(pessoaInterna.codigo)) {
                throw new Error("Cliente não existe na base de dados");
            }
            dsInternos = classes.getCachedDataSet(pessoaInterna.classe);
            estadoInternos = dsInternos.backupState();
            if (!dsInternos.findKey(pessoaInterna.chave)) {
                throw new Error("Cliente não existe na base de dados");
            }
            dsCliente = dsInternos;
        }

        var dadosPrincipais = {
            chave: dsCliente.num("CHAVE"),
            codigo: dsCliente.str("CODIGO"),
            nome: dsCliente.str("NOME"),
            razaoSocial: dsCliente.str("APELIDO"),
            cpfcnpj: dsCliente.str("CGCCPF"),
            classe: dsCliente.num("CLASSE") ? DBKey.from(dsCliente.num("CLASSE")).str("NOME") : "",
            segmento: dsCliente.num("SEGMENTO") ? DBKey.from(dsCliente.num("SEGMENTO")).str("NOME") : "",
            matrizGrupo: dsCliente.num("GRUPO") ? DBKey.from(dsCliente.num("GRUPO")).str("NOME") : "",
            fone: dsCliente.str("FONE"),
            celular: dsCliente.str("CELULAR"),
            email: dsCliente.str("EMAIL"),
            emailAlternativo: dsCliente.str("EMAILALTERNATIVO"),
            emailBoleto: dsCliente.str("EMAILBOLETO"),
            homepage: dsCliente.str("HOMEPAGE"),
            vendedor: dsCliente.num("REPRESENTA") ? DBKey.from(dsCliente.num("REPRESENTA")).str("NOME") : "",
            zonaRepresentante: dsCliente.num("ZONA") ? DBKey.from(dsCliente.num("ZONA")).str("NOME") : "",
            observacao: dsCliente.str("OBSERVACAO"),

            // Bloco Fiscal
            fiscal: {
                compFiscal: dsCliente.num("COMPORTFIS") ? DBKey.from(dsCliente.num("COMPORTFIS")).str("NOME") : "",
                inscEstadual: dsCliente.str("INSCRESTAD"),
                inscMunicipal: dsCliente.str("INSCRMUNIC"),
                tipoEnteGov: dsCliente.num("TPENTEGOV") ? DBKey.from(dsCliente.num("TPENTEGOV")).str("NOME") : "",
                caracteristica: dsCliente.num("CARACTERISTICA") ? DBKey.from(dsCliente.num("CARACTERISTICA")).str("NOME") : "",
                suframa: dsCliente.str("SUFRAMA"),
                validadeSuframa: dsCliente.date("VALIDADESUFRAMA") ? dsCliente.date("VALIDADESUFRAMA").toString("YYYY-MM-DD") : null,
                obsSuframa: dsCliente.str("OBSSUFRAMA")
            },

            // Bloco Documentos/Pessoal
            pessoal: {
                rg: dsCliente.str("RG"),
                emissorRg: dsCliente.str("RGEMISSOR"),
                emissaoRg: dsCliente.date("RGEMISSAO") ? dsCliente.date("RGEMISSAO").toString("YYYY-MM-DD") : null,
                cnh: dsCliente.str("CNH"),
                categHabilit: dsCliente.str("CNHCATEGORIA"),
                passaporte: dsCliente.str("PASSAPORTE"),
                cartProfissional: dsCliente.str("CARTPROFIS"),
                emissaoCartProfis: dsCliente.date("CTPEMISSAO") ? dsCliente.date("CTPEMISSAO").toString("YYYY-MM-DD") : null,
                nascimento: dsCliente.date("NASCIMENTO") ? dsCliente.date("NASCIMENTO").toString("YYYY-MM-DD") : null,
                sexo: dsCliente.str("SEXO"),
                nomePai: dsCliente.str("NOMEPAI"),
                nomeMae: dsCliente.str("NOMEMAE"),
                nacionalidade: dsCliente.num("NACIONALID") ? DBKey.from(dsCliente.num("NACIONALID")).str("NOME") : "",
                naturalidade: dsCliente.num("NATURALIDADE") ? DBKey.from(dsCliente.num("NATURALIDADE")).str("NOME") : "",
                estadoCivil: dsCliente.num("ESTADCIVIL") ? DBKey.from(dsCliente.num("ESTADCIVIL")).str("NOME") : ""
            },

            // Endereço Principal
            enderecoPrincipal: {
                cep: dsCliente.str("CEP"),
                logradouro: dsCliente.str("LOGRADOURO"),
                numero: dsCliente.str("NUMERO"),
                complemento: dsCliente.str("COMPLEMENTO"),
                pontoRefer: dsCliente.str("PONTOREFER"),
                tipoLogradouro: dsCliente.num("TIPOLOGRADOURO") ? DBKey.from(dsCliente.num("TIPOLOGRADOURO")).str("NOME") : "",
                bairro: dsCliente.num("SUBLOCALIDADE") ? DBKey.from(dsCliente.num("SUBLOCALIDADE")).str("NOME") : "",
                cidade: dsCliente.num("LOCALIDADE") ? DBKey.from(dsCliente.num("LOCALIDADE")).str("NOME") : "",
                uf: dsCliente.num("UF") ? DBKey.from(dsCliente.num("UF")).str("CODIGO") : "",
                pais: dsCliente.num("PAIS") ? DBKey.from(dsCliente.num("PAIS")).str("NOME") : "",
                zona: dsCliente.num("ZONACIDADE") ? DBKey.from(dsCliente.num("ZONACIDADE")).str("NOME") : ""
            },
            enderecosAdicionais: []
        };

        var where = queryUtilities.clauseWhere("WHERE", "ENTIDADE", "=", dsCliente.num("CHAVE"));
        var sql = "SELECT CHAVE, CLASSE, CEP, TIPOLOGRADOURO, LOGRADOURO, NUMERO, COMPLEMENTO, LOCALIDADE, UF, SUBLOCALIDADE, ENTREGA, COBRANCA " +
            "FROM VINCULA " + where;

        var dsEnderecos = database.query(sql);
        while (!dsEnderecos.eof) {
            dadosPrincipais.enderecosAdicionais.push({
                chave: dsEnderecos.num("CHAVE"),
                classe: dsEnderecos.num("CLASSE") ? DBKey.from(dsEnderecos.num("CLASSE")).str("NOME") : "",
                cep: dsEnderecos.str("CEP"),
                logradouro: dsEnderecos.str("LOGRADOURO"),
                numero: dsEnderecos.str("NUMERO"),
                complemento: dsEnderecos.str("COMPLEMENTO"),
                tipoLogradouro: dsEnderecos.num("TIPOLOGRADOURO") ? DBKey.from(dsEnderecos.num("TIPOLOGRADOURO")).str("NOME") : "",
                cidade: dsEnderecos.num("LOCALIDADE") ? DBKey.from(dsEnderecos.num("LOCALIDADE")).str("NOME") : "",
                uf: dsEnderecos.num("UF") ? DBKey.from(dsEnderecos.num("UF")).str("CODIGO") : "",
                bairro: dsEnderecos.num("SUBLOCALIDADE") ? DBKey.from(dsEnderecos.num("SUBLOCALIDADE")).str("NOME") : "",
                entrega: dsEnderecos.str("ENTREGA") === 'T',
                cobranca: dsEnderecos.str("COBRANCA") === 'T'
            });
            dsEnderecos.next();
        }

        return [dadosPrincipais];

    } finally {
        dsClientes.restoreState(estadoClientes);
        if (dsInternos) {
            dsInternos.restoreState(estadoInternos);
        }
    }
};
