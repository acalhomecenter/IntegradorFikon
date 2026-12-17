/* global AcalClienteService */
var classes = require('@nginstack/engine/context/classes');
__includeOnce(-1895834526); /* /products/Erp Core/library/integração/Acal/AcalClienteService.ijs */

/*
 * ACAL - teste do ajuste "consultor comprando para si mesmo" no AcalClienteService (depois de aplicar no VFS).
 * Não grava nada:
 *   - consultarCliente só lê;
 *   - cadastrarCliente com o MESMO código do vendedor devolve o cadastro existente sem alterar, e com outro
 *     código é recusado. Antes desses dois casos o teste confere que o CPF está SÓ no vendedor 1495630 (se
 *     existir um cliente com o mesmo CPF, cadastrarCliente atualizaria esse cliente — aí o teste aborta).
 *   Silvio Moreira de Souza Junior - CPF 083.019.574-25 - chave 1495630 - código C527387 - classe Vendedores
 * Revisado pelo Douglas em 15/12/2026.
 */
var CPF = '083.019.574-25';
var CODIGO = 'C527387';
var CHAVE_ESPERADA = 1495630;

var servico = new AcalClienteService();
var relatorio = {};

if (typeof servico._ehPessoaInternaAceitaComoCliente !== 'function') {
    throw new Error('O ajuste ainda não foi aplicado no AcalClienteService.ijs.');
}
var pessoaAtual = servico._localizarEntidadePorDocumento(servico.validaEFormataCGCCPF(CPF));
if (!pessoaAtual || pessoaAtual.chave !== CHAVE_ESPERADA || pessoaAtual.ehCliente) {
    throw new Error('Teste abortado: o CPF não está só no vendedor ' + CHAVE_ESPERADA +
        ' e cadastrarCliente gravaria. Encontrado: ' + JSON.stringify(pessoaAtual));
}

/* 1. Consulta (GET) deve achar o vendedor */
try {
    var consulta = servico.consultarCliente(CPF);
    relatorio.consultaVendedor = {
        chave: consulta[0].chave,
        codigo: consulta[0].codigo,
        classe: consulta[0].classe,
        ok: consulta[0].chave === CHAVE_ESPERADA && consulta[0].codigo === CODIGO
    };
} catch (erro) {
    relatorio.consultaVendedor = 'ERRO: ' + erro.message;
}

/* 2. Cadastro (POST) com o mesmo código deve devolver o cadastro existente, sem alterar */
try {
    var cadastro = servico.cadastrarCliente({ cpfcnpj: CPF, nome: 'SILVIO MOREIRA DE SOUZA JUNIOR', codigo: CODIGO });
    relatorio.cadastroMesmoCodigo = {
        chave: cadastro.chave,
        codigo: cadastro.codigo,
        existente: cadastro.existente,
        ok: cadastro.chave === CHAVE_ESPERADA && cadastro.existente === true
    };
} catch (erro) {
    relatorio.cadastroMesmoCodigo = 'ERRO: ' + erro.message;
}

/* 3. Cadastro (POST) com outro código deve continuar recusando */
try {
    servico.cadastrarCliente({ cpfcnpj: CPF, nome: 'SILVIO MOREIRA DE SOUZA JUNIOR', codigo: 'C999999999' });
    relatorio.cadastroOutroCodigo = 'ERRO NO TESTE: devia recusar e não recusou';
} catch (erro) {
    relatorio.cadastroOutroCodigo = 'ok, recusou: ' + erro.message;
}

/* Primeiro CPF de uma classe (lido do cache, estado restaurado) que atenda ao filtro do código. */
function primeiroCpf(classe, codigoAceito) {
    var cache = classes.getCachedDataSet(classe);
    var estado = cache.backupState();
    try {
        for (cache.first(); !cache.eof; cache.next()) {
            var cpf = cache.str('CGCCPF');
            if (cpf !== '' && codigoAceito(cache.str('CODIGO'))) {
                return { cpf: cpf, codigo: cache.str('CODIGO') };
            }
        }
        return null;
    } finally {
        cache.restoreState(estado);
    }
}

/* 4. Regressão: CPF de um cliente comum continua vindo da classe Clientes */
var clienteComum = primeiroCpf(-1895834525 /* Clientes / Pessoa Física */, function (codigo) {
    return codigo.charAt(0) === 'C';
});
if (clienteComum) {
    try {
        var consultaCliente = servico.consultarCliente(clienteComum.cpf);
        relatorio.consultaClienteComum = { classe: consultaCliente[0].classe, codigo: consultaCliente[0].codigo };
    } catch (erro) {
        relatorio.consultaClienteComum = 'ERRO: ' + erro.message;
    }
}

/* 5. Vendedor com código fora do padrão "C" + número continua "não existe" na consulta
      (se o mesmo CPF também estiver em Clientes, a consulta devolve o cliente: conferir o código no relatório) */
var foraDoPadrao = primeiroCpf(-1897050521 /* Vendedores */, function (codigo) {
    return codigo !== '' && codigo.charAt(0) !== 'C';
});
if (foraDoPadrao) {
    try {
        var consultaFora = servico.consultarCliente(foraDoPadrao.cpf);
        relatorio.consultaForaDoPadrao = 'CONFERIR: devolveu ' + consultaFora[0].codigo + ' (' + consultaFora[0].classe +
            ') para o vendedor ' + foraDoPadrao.codigo;
    } catch (erro) {
        relatorio.consultaForaDoPadrao = 'ok (' + foraDoPadrao.codigo + '): ' + erro.message;
    }
}

/* 6. Fornecedor continua "não existe" na consulta (se o mesmo CPF também estiver em Clientes, vem o cliente) */
var fornecedor = primeiroCpf(-2007888000 /* Fornecedores */, function () {
    return true;
});
if (fornecedor) {
    try {
        var consultaFornecedor = servico.consultarCliente(fornecedor.cpf);
        relatorio.consultaFornecedor = 'CONFERIR: devolveu ' + consultaFornecedor[0].codigo + ' (' +
            consultaFornecedor[0].classe + ') para o fornecedor ' + fornecedor.codigo;
    } catch (erro) {
        relatorio.consultaFornecedor = 'ok (' + fornecedor.codigo + '): ' + erro.message;
    }
}

JSON.stringify(relatorio, null, 2);
