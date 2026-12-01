/* global GerenciadorSchedulers, ConstGemcoIntegracao */
__includeOnce(-1896953055); /* GerenciadorSchedulers.ijs */
__includeOnce(-1890269120); /* ConstGemcoIntegracao.ijs */

const settings = require('@nginstack/engine/lib/settings/GeneralSettings').getInstance();
const padString = require('@nginstack/engine/lib/string/padString');
const inherits = require("@nginstack/engine/lib/object/inherits");

function GerenciadorSchedulersGemco() {
    GerenciadorSchedulers.apply(this, arguments);
}
inherits(GerenciadorSchedulersGemco, GerenciadorSchedulers);

GerenciadorSchedulersGemco.prototype.getIntegracaoHabilitada = function () {
    // Retorna TRUE se a flag na tela estiver marcada, ignorando a trava física de IP
    return settings.get(ConstGemcoIntegracao.Configuracao.PREFIXO_CONFIGURACAO + '.habilitada') === true;
};

GerenciadorSchedulersGemco.prototype.getIntervaloEmMinutos = function () {
    return settings.get(ConstGemcoIntegracao.Configuracao.PREFIXO_CONFIGURACAO + '.intervaloExecucaoProcessamentoDistribuido') || 5;
};

GerenciadorSchedulersGemco.prototype.getScriptsParaAgendamentoAutomatico = function () {
    const intervalo = this.intervaloEmMinutos;
    return [
        {
            nome: 'Gemco Integracao - Monitor de Cancelamentos',
            script: ConstGemcoIntegracao.Scripts.MONITOR_DE_CANCELAMENTOS,
            intervalo: '00:' + padString(intervalo, 2, 'right', '0')
        },
        {
            nome: 'Gemco Integracao - Monitor de Vendas PDV',
            script: ConstGemcoIntegracao.Scripts.MONITOR_DE_VENDAS,
            intervalo: '00:' + padString(intervalo, 2, 'right', '0')
        },
        {
            nome: 'Gemco Integracao - Exportador',
            script: ConstGemcoIntegracao.Scripts.EXPORTACAO_VIA_WEBHOOK,
            intervalo: '00:' + padString(intervalo, 2, 'right', '0')
        },
        {
            nome: 'Gemco Integracao - Monitor de Transferência',
            script: ConstGemcoIntegracao.Scripts.MONITOR_DE_TRANSFERENCIA,
            intervalo: '00:' + padString(intervalo, 2, 'right', '0')
        },
         {
            nome: 'Gemco Integracao - Monitor de Caixa',
            script: ConstGemcoIntegracao.Scripts.MONITOR_DE_CAIXA,
            intervalo: '00:' + padString(intervalo, 2, 'right', '0')
        }

    ];
};
