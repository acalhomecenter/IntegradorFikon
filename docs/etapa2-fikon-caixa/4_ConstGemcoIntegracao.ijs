function ConstGemcoIntegracao() { }

ConstGemcoIntegracao.Configuracao = function () { };
ConstGemcoIntegracao.Configuracao.PREFIXO_CONFIGURACAO = 'inn.integracao.webhookPdv';

ConstGemcoIntegracao.Eventos = function () { };
ConstGemcoIntegracao.Eventos.INTEGRACAO_GEMCO = -1890269105; /* Eventos de Integração Gemco*/
ConstGemcoIntegracao.Eventos.CARGA_VENDAS = -1890268411; /* Eventos De Venda */
ConstGemcoIntegracao.Eventos.TRANFERENCIA = -1890268277; /* Eventos de Tranferencia */
ConstGemcoIntegracao.Eventos.CAIXA = -1890268207; /* Eventos de Caixa Gemco */

ConstGemcoIntegracao.Integracao = function () { };
ConstGemcoIntegracao.Integracao.EXPORTACAO_EVENTOS = -1890269107; /* Exportação Gemco Integração */
ConstGemcoIntegracao.Integracao.EXPORTACAO_EVENTOS_VENDA = -1890268408; /* Exportação Gemco Vendas */
ConstGemcoIntegracao.Integracao.EXPORTACAO_EVENTOS_TRANSFERENCIA = -1890268276; /* Exportação Gemco Transferencia */
ConstGemcoIntegracao.Integracao.EXPORTACAO_EVENTOS_CAIXA = -1890268208; /* Exportação Gemco Lancamentos Caixa */

/*
 * NOVO: classes de cadastro da integração.
 * ESTABELECIMENTOS_CAIXA: vínculos (tabela VINCULA) com os estabelecimentos cujos caixas exportam sangria,
 * fundo de troco, sobra e falta, cada um com a sua data de corte (ESTABELECI e DATA, em Vínculos de Estabelecimentos). É editada pela grade
 * "Estabelecimentos do caixa" da tela Configurações Gemco Integração.
 */
ConstGemcoIntegracao.Classes = function () { };
ConstGemcoIntegracao.Classes.ESTABELECIMENTOS_CAIXA = -1890268202; /* Vinculos entre estabelecimentos e integrações gemco */

ConstGemcoIntegracao.Ambiente = function () { };
ConstGemcoIntegracao.Ambiente.HOMOLOGACAO = 'Homologação';
ConstGemcoIntegracao.Ambiente.PRODUCAO = 'Produção';

ConstGemcoIntegracao.Scripts = function () { };
ConstGemcoIntegracao.Scripts.MONITOR_DE_CANCELAMENTOS = -1890269089;
ConstGemcoIntegracao.Scripts.EXPORTACAO_VIA_WEBHOOK = -1890269109;
ConstGemcoIntegracao.Scripts.INICIALIZACAO_DOS_SCHEDULERS = -1890269115;
ConstGemcoIntegracao.Scripts.MONITOR_DE_VENDAS = -1890268409;
ConstGemcoIntegracao.Scripts.MONITOR_DE_TRANSFERENCIA = -1890268275;
ConstGemcoIntegracao.Scripts.MONITOR_DE_CAIXA = -1890268205; /* Gemco Integracao - Monitor Caixa.ijs */
