/* ===================================================================================
 * FikonRecursosService.ijs - trechos revisados (cadastrarRecurso + 2 helpers novos +
 * ajuste no atualizarRecurso). Colar os helpers antes de cadastrarRecurso.
 * =================================================================================== */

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

/* -----------------------------------------------------------------------------------
 * PRÓXIMA ENTREGA (fora do escopo de 10/12/2026: só o cadastrarRecurso vai agora).
 * atualizarRecurso: substituir o bloco das linhas 1611-1625 (var procedencia ... fim do if) por:
 *
 *     var codigoProcedencia = this._lerCodigoProcedencia(registro);
 *     var procedencia = codigoProcedencia ? this._resolverProcedencia(codigoProcedencia) : null;
 *
 * tirar a linha da procedência do array chavesResolvidas (linha 1662) e, logo depois do
 * chavesResolvidas.forEach (após a linha 1670), acrescentar:
 *
 *     if (codigoProcedencia !== undefined) {
 *         recursos.setField('procedenci', procedencia); // null quando o payload mandou vazio: limpa
 *     }
 * ----------------------------------------------------------------------------------- */