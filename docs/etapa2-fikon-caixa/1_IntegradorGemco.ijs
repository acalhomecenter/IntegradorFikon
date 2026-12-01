/* globals ProcessadorPendencias, ExportadorGemcoIntegracao, ConstGemcoIntegracao */
__includeOnce(-1896953245); /* ProcessadorPendencias.ijs */
__includeOnce(-1890269110); /* ExportadorGemcoIntegracao.ijs */
__includeOnce(-1890269120); /* ConstGemcoIntegracao.ijs */

var inherits = require("@nginstack/engine/lib/object/inherits");

function IntegradorGemco() {
    ProcessadorPendencias.apply(this);
    this.qtdLimiteRegistros = 1000;
    this.log = []; // <-- LOG
}
inherits(IntegradorGemco, ProcessadorPendencias);

IntegradorGemco.prototype.getClasseIntegracao = function () {
    return -1890269108; /* Fikon: consulta as classes filhas de integração (Integração, Vendas, Transferência, Caixa). */
};

IntegradorGemco.prototype.internoObtemConverter = function (classeIntegracao) {
    let converter = null;
    if (classeIntegracao == ConstGemcoIntegracao.Integracao.EXPORTACAO_EVENTOS ||
            classeIntegracao == ConstGemcoIntegracao.Integracao.EXPORTACAO_EVENTOS_VENDA ||
            classeIntegracao == ConstGemcoIntegracao.Integracao.EXPORTACAO_EVENTOS_TRANSFERENCIA ||
            classeIntegracao == ConstGemcoIntegracao.Integracao.EXPORTACAO_EVENTOS_CAIXA) {
        if (!this._ExportadorGemcoIntegracao) {
            this._ExportadorGemcoIntegracao = new ExportadorGemcoIntegracao();
        }
        converter = this._ExportadorGemcoIntegracao;
    } else {
        throw new Error('Script converter não implementado.');
    }
    return converter;
};
