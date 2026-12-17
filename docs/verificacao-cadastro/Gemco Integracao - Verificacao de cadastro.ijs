/* global log, getStackTrace, ConstGemcoIntegracao */
/*
 * Gemco Integracao - Verificação diária de cadastro.
 * Agendado pelo GerenciadorSchedulersGemco (período diário). Também roda colado no Scratchpad: o relatório é o
 * resultado da última expressão. Só LÊ: não altera nenhum cadastro.
 *
 * Verifica, nos Materiais e Produtos (-1897050565) e nos códigos de barras dos recursos (-1897047986):
 *   1. produto sem procedência (PROCEDENCI vazio);
 *   2. mais de um produto com o mesmo código (RECURSO.CODIGO, sem diferenciar maiúsculas e espaços nas pontas);
 *   3. mesmo código (Gtin 12, 13, 14, código de embalagem ou código antigo, sem zeros à esquerda) em produtos
 *      diferentes;
 *   4. mesmo código gravado mais de uma vez no mesmo produto (códigos de barras entre si; código antigo só com
 *      outro código antigo: código antigo igual ao Gtin do próprio produto não é pendência).
 * Com pendência: resumo no log do Engine e e-mail para os destinatários da configuração
 * inn.integracao.webhookPdv.emailsVerificacaoCadastro (separados por ";" ou ","). Sem a configuração, só o log.
 * Lê só pelo cache (RECURSO e CODIGO têm cache), restaurando o estado de cada DataSet compartilhado.
 * Falhas são registradas no log e não relançadas: tarefa agendada que falha é reexecutada a cada minuto.
 * Revisado pelo Douglas em 10/12/2026. 14/12/2026: Código Antigo incluído nos itens 3 e 4.
 */
__includeOnce(-1890269120); /* ConstGemcoIntegracao.ijs */
const Email = require('@nginstack/engine/lib/email/Email.js');
const settings = require('@nginstack/engine/lib/settings/GeneralSettings').getInstance();
const classes = require('@nginstack/engine/context/classes');
const dbCache = require('@nginstack/engine/context/dbCache');

const CONFIG_DESTINATARIOS = ConstGemcoIntegracao.Configuracao.PREFIXO_CONFIGURACAO + '.emailsVerificacaoCadastro';
const LIMITE_LINHAS_POR_ITEM = 200; /* para o e-mail não ficar gigante; o total sempre aparece */

const CLASSES_CODIGO_BARRAS = {};
CLASSES_CODIGO_BARRAS[-1897054264] = 'Gtin 13';
CLASSES_CODIGO_BARRAS[-1897035954] = 'Gtin 14';
CLASSES_CODIGO_BARRAS[-1896953648] = 'Gtin 12';
CLASSES_CODIGO_BARRAS[1551538] = 'Código de Embalagem';
CLASSES_CODIGO_BARRAS[-1897036323] = 'Código Antigo';

/**
 * Percorre um DataSet de cache do início ao fim, sem deixar índice, filtro ou posição alterados.
 * @param {DataSet} ds DataSet compartilhado do cache.
 * @param {function(DataSet)} acao Função chamada em cada registro.
 */
function percorreCache(ds, acao) {
    const estado = ds.backupState();
    try {
        for (ds.first(); !ds.eof; ds.next()) {
            acao(ds);
        }
    } finally {
        ds.restoreState(estado);
    }
}

/**
 * Número do código de barras sem espaços e sem zeros à esquerda (GTIN 13 e 14 do mesmo número batem).
 * @param {string} texto Código como está gravado.
 * @returns {string}
 */
function numeroDoCodigo(texto) {
    let valor = '';
    if (texto) {
        valor = String(texto).trim();
    }
    while (valor.length > 1 && valor.charAt(0) === '0') {
        valor = valor.substr(1);
    }
    return valor;
}

/**
 * Descrição do produto para o relatório: código, nome, chave e se está inativo.
 * @param {Object} produto Produto guardado por verificaCadastro.
 * @returns {string}
 */
function descreveProduto(produto) {
    let texto = produto.codigo + ' - ' + produto.nome + ' (chave ' + produto.chave;
    if (!produto.ativo) {
        texto += ', inativo';
    }
    return texto + ')';
}

/**
 * Lê os produtos e os códigos de barras e devolve as pendências encontradas.
 * @returns {Object} { semProcedencia: [], codigoRepetido: [], gtinEmProdutosDiferentes: [], gtinRepetidoNoProduto: [] }
 */
function verificaCadastro() {
    const produtos = {}; /* chave do recurso -> { chave, codigo, nome, ativo } */
    const porCodigo = {}; /* código normalizado -> [chaves] */
    const semProcedencia = [];

    percorreCache(classes.getCachedDataSet(-1897050565 /* Materiais e Produtos */), function (ds) {
        const produto = {
            chave: ds.num('CHAVE'),
            codigo: ds.str('CODIGO'),
            nome: ds.str('NOME'),
            ativo: !ds.val('INATIVO')
        };
        produtos[produto.chave] = produto;

        if (!ds.num('PROCEDENCI')) {
            semProcedencia.push(descreveProduto(produto));
        }

        const codigoNormalizado = produto.codigo.trim().toUpperCase();
        if (codigoNormalizado === '') {
            return; /* sem código não entra na comparação de código repetido */
        }
        if (!porCodigo[codigoNormalizado]) {
            porCodigo[codigoNormalizado] = [];
        }
        porCodigo[codigoNormalizado].push(produto.chave);
    });

    const codigoRepetido = [];
    Object.keys(porCodigo).forEach(function (codigoNormalizado) {
        const chaves = porCodigo[codigoNormalizado];
        if (chaves.length > 1) {
            codigoRepetido.push(codigoNormalizado + ': ' + chaves.map(function (chave) {
                return descreveProduto(produtos[chave]);
            }).join(' | '));
        }
    });

    const porGtin = {}; /* gtin -> { chave do recurso -> [ 'tipo chave do código' ] } */
    percorreCache(classes.getCachedDataSet(-1897047986 /* Códigos de Recurso */), function (ds) {
        const tipo = CLASSES_CODIGO_BARRAS[ds.num('CLASSE')];
        const mae = ds.num('MAE');
        const gtin = numeroDoCodigo(ds.str('CODIGO'));
        if (!tipo || !gtin || !produtos[mae]) {
            return; /* só código de barras de Materiais e Produtos */
        }
        if (!porGtin[gtin]) {
            porGtin[gtin] = {};
        }
        if (!porGtin[gtin][mae]) {
            porGtin[gtin][mae] = [];
        }
        porGtin[gtin][mae].push({ tipo: tipo, chave: ds.num('CHAVE') });
    });

    const gtinEmProdutosDiferentes = [];
    const gtinRepetidoNoProduto = [];
    Object.keys(porGtin).forEach(function (gtin) {
        const maes = Object.keys(porGtin[gtin]);
        if (maes.length > 1) {
            gtinEmProdutosDiferentes.push(gtin + ': ' + maes.map(function (mae) {
                return descreveProduto(produtos[mae]);
            }).join(' | '));
        }
        /* No mesmo produto, os códigos de barras (Gtin 12/13/14 e embalagem) continuam comparados entre si, como
           antes; o Código Antigo só é comparado com outro Código Antigo (igual ao Gtin do próprio produto é normal). */
        maes.forEach(function (mae) {
            const porTipo = {};
            porGtin[gtin][mae].forEach(function (registro) {
                const grupo = registro.tipo === 'Código Antigo' ? 'Código Antigo' : 'Código de barras';
                if (!porTipo[grupo]) {
                    porTipo[grupo] = [];
                }
                porTipo[grupo].push(registro.tipo + ' ' + registro.chave);
            });
            Object.keys(porTipo).forEach(function (tipo) {
                if (porTipo[tipo].length > 1) {
                    gtinRepetidoNoProduto.push(gtin + ' em ' + descreveProduto(produtos[mae]) + ': ' +
                        porTipo[tipo].join(', '));
                }
            });
        });
    });

    return {
        semProcedencia: semProcedencia,
        codigoRepetido: codigoRepetido,
        gtinEmProdutosDiferentes: gtinEmProdutosDiferentes,
        gtinRepetidoNoProduto: gtinRepetidoNoProduto
    };
}

/**
 * Monta o texto de um item do relatório (título, total e as linhas em ordem, até o limite).
 * @param {string} titulo Título do item.
 * @param {string[]} linhas Pendências do item.
 * @returns {string}
 */
function secao(titulo, linhas) {
    const ordenadas = linhas.slice().sort(); /* comparação simples de texto, sem localeCompare */
    let texto = titulo + ': ' + ordenadas.length + '\r\n';
    ordenadas.slice(0, LIMITE_LINHAS_POR_ITEM).forEach(function (linha) {
        texto += '  - ' + linha + '\r\n';
    });
    if (ordenadas.length > LIMITE_LINHAS_POR_ITEM) {
        texto += '  ... e mais ' + (ordenadas.length - LIMITE_LINHAS_POR_ITEM) + '\r\n';
    }
    return texto + '\r\n';
}

/**
 * Destinatários da configuração; vazio quando ela não existe ou não foi preenchida.
 * @returns {string[]}
 */
function destinatarios() {
    let valor = '';
    try {
        valor = settings.get(CONFIG_DESTINATARIOS); /* devolve undefined quando a configuração não existe */
    } catch (erro) {
        log.write('Verificação de cadastro: não foi possível ler ' + CONFIG_DESTINATARIOS + ': ' + erro.message);
        return [];
    }
    if (!valor) {
        return [];
    }
    return String(valor).split(',').join(';').split(';').map(function (email) {
        return email.trim();
    }).filter(function (email) {
        return email !== '';
    });
}

/**
 * Executa a verificação, grava o resumo no log e manda o e-mail quando há pendência.
 * @returns {string} Relatório completo.
 */
function executaVerificacao() {
    const resultado = verificaCadastro();
    const totalPendencias = resultado.semProcedencia.length + resultado.codigoRepetido.length +
        resultado.gtinEmProdutosDiferentes.length + resultado.gtinRepetidoNoProduto.length;
    const base = dbCache.dbName.toUpperCase();

    let relatorio = 'Verificação de cadastro de produtos - base ' + base + ' - ' +
        new Date().toString('dd/mm/yyyy hh:nn') + '\r\n\r\n';
    relatorio += secao('1. Produtos sem procedência', resultado.semProcedencia);
    relatorio += secao('2. Código de produto repetido', resultado.codigoRepetido);
    relatorio += secao('3. Mesmo código de barras / código antigo em produtos diferentes', resultado.gtinEmProdutosDiferentes);
    relatorio += secao('4. Mesmo código de barras / código antigo repetido no mesmo produto', resultado.gtinRepetidoNoProduto);
    relatorio += totalPendencias ? 'Total de pendências: ' + totalPendencias : 'Nenhuma pendência encontrada.';

    log.write('Verificação de cadastro (' + base + '): ' + totalPendencias + ' pendência(s) - sem procedência: ' +
        resultado.semProcedencia.length + ', código repetido: ' + resultado.codigoRepetido.length +
        ', GTIN em produtos diferentes: ' + resultado.gtinEmProdutosDiferentes.length +
        ', GTIN repetido no produto: ' + resultado.gtinRepetidoNoProduto.length + '.');

    if (totalPendencias) {
        const emails = destinatarios();
        if (emails.length) {
            try {
                const mail = new Email();
                mail.subject = 'Verificação de cadastro de produtos: ' + totalPendencias + ' pendência(s) - Base: ' + base;
                mail.content = relatorio + '\r\n\r\n * E-mail automático da rotina de verificação de cadastro. Não responda.';
                emails.forEach(function (email) {
                    mail.addRecipient(email);
                });
                mail.send();
            } catch (erro) {
                log.write('Verificação de cadastro: falha ao enviar o e-mail: ' + erro.message);
            }
        }
    }
    return relatorio;
}

let saida = '';
try {
    saida = executaVerificacao();
} catch (erro) {
    saida = 'Verificação de cadastro: falha na execução: ' + erro.message;
    log.write(saida + '\r\n' + getStackTrace(erro));
}
saida;
