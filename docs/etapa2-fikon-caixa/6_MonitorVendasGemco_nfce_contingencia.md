# Venda com NFC-e autorizada após contingência não vai para o Gemco

Arquivo do VFS (ACAL): `/products/Fikon/library/integração/monitores/MonitorVendasGemco.ijs` (chave -1890268410).
Revisado pelo Douglas em 16/12/2026: ajuste do monitor aprovado; scratchpad 7 refeito com as correções dele.
A 2045589 (107/U05) está no Gemco sem registro na fila: se a versão do pedido mudar, o monitor corrigido manda de novo,
mas a ApiAcal confere a chave no Gemco e responde "Cupom já estava gravado no Gemco" (não duplica).

## Problema (16/12/2026)
A nota 143/U06 da DM (14/12/2026 12:17, PDVDM03, R$ 94,97, chave 23261207201916001392650060000001439081250823)
não entrou na fila FIKON → Gemco e não existe na MOV_SAIDA.

- O monitor só exporta venda com `STATUSNFE = ENVIADA` (-1894641856).
- Essa NFC-e foi emitida em contingência e, ao ser autorizada, ficou com **-1897023758 "Enviada com Sucesso após
  Contingência"** (a mesma constante do Store: `StoreStatus.NFCe.Status.Contingencia.ENVIADA_COM_SUCESSO`, e do
  `FikonPedidoService.STATUS_NFCE_ENVIADA_APOS_CONTINGENCIA`). O comentário do monitor supunha que o status voltava a
  "Enviada" — não volta.
- Na ACAL, desde junho, só a DM teve vendas assim: 4 (2045503, 2045530, 2045589 de 25/11 e 2249556 de 14/12).
  No Gemco só a 107/U05 (2045589) existe; faltam **103/U05, 105/U05 (25/11) e 143/U06 (14/12)**.

## Ajuste no monitor
Trocar o `getExtraSQLFilter`:

```javascript
/**
 * Status da NFC-e autorizada depois de emitida em contingência ("Enviada com Sucesso após Contingência").
 * O StatusNFe do erp-core não tem essa constante; é a mesma do Store (StoreStatus.NFCe.Status.Contingencia.ENVIADA_COM_SUCESSO).
 * @type {number}
 */
MonitorVendasGemco.STATUS_NFCE_ENVIADA_APOS_CONTINGENCIA = -1897023758;

/**
 * Envia a venda somente depois da autorização da NFC-e: enviada normalmente ou enviada com sucesso após a
 * contingência (o status não volta para "Enviada").
 * @return {string}
 */
MonitorVendasGemco.prototype.getExtraSQLFilter = function () {
    return ' ' + queryUtilities.clauseWhereOfKeys('and', 'p.STATUSNFE', [
        StatusNFe.ENVIADA,
        MonitorVendasGemco.STATUS_NFCE_ENVIADA_APOS_CONTINGENCIA
    ]) + ' ';
};
```

Daqui para a frente o monitor pega a venda quando a NFC-e da contingência é autorizada (a VERSAO do pedido muda).
As 3 que já passaram não voltam sozinhas (o monitor só lê versões novas): scratchpad
`7_scratchpad-enfileirar-vendas-contingencia.js`.

## Atenção às datas
A ApiAcal publicada e a SP_FIKON_INTEGRA_CUPOM_MOV_SAIDA de produção ainda usam a data do processamento
(correção pronta: ApiAcal no GitHub + sql/66). Se as vendas de 25/11 e 14/12 forem enviadas antes disso, entram no Gemco
com a data do envio e precisam de um acerto como o sql/67.
