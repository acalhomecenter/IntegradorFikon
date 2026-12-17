# Consultor comprando para si mesmo: vendedor/funcionário aceito como cliente na integração

Arquivo do VFS (ACAL): `/products/Erp Core/library/integração/Acal/AcalClienteService.ijs` (chave -1895834526).
Base de comparação: versão atual da ACAL (alterada em 24/11/2026 14:24; conferida pelo conteúdo do banco em 15/12).
Revisado pelo Douglas em 15/12/2026 (aprovado com ajustes — já incorporados abaixo). Mantida a restrição de
código (decisão do usuário em 15/12, depois de considerar tirá-la).

## Problema (15/12/2026, franquia Aracati)
O consultor tenta fazer um pedido em nome próprio e o pedido não integra:
`O CPF/CNPJ 083.019.574-25 já está cadastrado na classe Vendedores (chave 1495630, código C527387, nome SILVIO MOREIRA DE SOUZA JUNIOR ). Verifique o cadastro antes de enviar o cliente.`

- O consultor entrou na FIKON como **cliente** pela integração do Gemco (código `C` + CODCLI) e depois teve a
  classe trocada para **Vendedores** (Silvio: em 10/12/2026 por rodrigo.cunha). Há 66 vendedores/funcionários
  com código de cliente (`C` + número) na ACAL.
- A ApiAcal (`garantirClienteFikon`), antes de enviar o pedido, consulta o cliente pelo CPF
  (`GET /api-acal/api/v1/cliente`) e só confere o `codigo` devolvido (não faz PUT nem olha a classe).
  `consultarCliente` só procura em **Clientes** → "não existe" → a ApiAcal põe o cliente na fila do
  IntegradorFikon → `cadastrarCliente` recusa porque o CPF está em **Vendedores** → o pedido nunca sai.
- O pedido aceita a pessoa: `AppAcalPedidoService._obtemPessoa` procura em **Pessoas** (-2007890000) pela
  chave, CPF e código. Já existem 67 pedidos na ACAL com PESSOA em Vendedores/Funcionários (7 pessoas).

## Ajuste
1. **Auxiliares novos**: classes aceitas (Vendedores -1897050521 e Funcionários -2007886900, com filhas) e o
   padrão de código da integração (`C` + só dígitos).
2. **`consultarCliente`**: se o CPF não estiver em Clientes, aceita o cadastro de vendedor/funcionário **só se o
   código for de cliente da integração** (`C` + número). Funcionário do RH com outro código continua "não existe".
3. **`cadastrarCliente`**: se o CPF for de vendedor/funcionário **com o mesmo código** enviado, devolve esse
   cadastro como existente **sem alterar nada nele**. Código diferente continua recusado com a mensagem atual.

`atualizarCliente` não muda (o IntegradorFikon só usa o POST; a rota 9600 é a única que usa este service).

Ponto de negócio a confirmar: no pedido do consultor para ele mesmo, ele fica como cliente e como vendedor
(comissão sobre a própria compra).

## Trechos

### 1. Auxiliares (logo depois de `_ehCadastroProvisorio`)
```javascript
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
```

### 2. `cadastrarCliente`
JSDoc — trocar a linha `* criar outro. Se existir em outra classe de Entidades, recusa, como faz a tela.` por:
```javascript
 * criar outro. Se existir em outra classe de Entidades, recusa, como faz a tela; a exceção é o
 * vendedor/funcionário com o mesmo código enviado (consultor que compra para si mesmo), que é
 * devolvido como existente sem nenhuma alteração.
```
Trocar o bloco `if (!existente.ehCliente) { throw ... }` por:
```javascript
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
```

### 3. `consultarCliente`
Trocar o JSDoc e o início (até o `if (!dsCliente.find(documentoLimpo)) { throw ... }`, inclusive) por:
```javascript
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
```
(o restante, a partir de `var dadosPrincipais = {`, fica igual)

E trocar o `finally` do fim da função:
```javascript
    } finally {
        dsClientes.restoreState(estadoClientes);
        if (dsInternos) {
            dsInternos.restoreState(estadoInternos);
        }
    }
};
```
(sai o `var bkpIndex = ...` / `var bkpBookmark = ...` do início e o `dsCliente.indexFieldNames = bkpIndex; dsCliente.bookmark = bkpBookmark;` do `finally`)

## Teste
Scratchpad, ACAL, só leitura — depois de aplicar: `2_scratchpad-teste-consultor-como-cliente.js`.
Depois: um pedido real do consultor para ele mesmo pela ApiAcal, até gerar a nota.
