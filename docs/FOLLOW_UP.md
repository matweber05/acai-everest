# Follow-up automático pelo WhatsApp (SAVIA)

## Situação

Publicado em produção em 28/12/2026 (migration 038, função `followup-worker` e agendamento a cada minuto). **Os envios estão desligados** e nenhuma mensagem de follow-up foi enviada. Os testes foram feitos com uma Meta simulada.

## Como funciona

```
cron (1 min) ─► followup-worker ─► fu_tick()  decide e enfileira ─► envio da integração existente ─► Meta
respostas, pedidos, vendas, opt-out ─► gatilhos no banco pausam ou encerram a cadência
```

- Motor: `supabase/migrations/20261013000038_follow_up.sql`. Usa as mesmas conversas, mensagens e modelos do WhatsApp.
- Antes de cada envio revalida: automação ativa, opt-out, compra, resposta, lead encerrado, telefone, dia e horário, limite por contato, autorização, aprovação e janela de 24 h.
- Dentro da janela sai o texto livre; fora dela, o modelo aprovado. Sem modelo, a cadência é bloqueada com o motivo.
- Cada etapa tem um identificador único que também é o da mensagem: não sai duas vezes.

## Onde fica

| Tela | O que faz |
|---|---|
| Follow-up → Automações | Criar, editar, duplicar, ativar, pausar, arquivar, simular e testar |
| Follow-up → Execuções | Aprovar, pausar, retomar, cancelar, registrar resultado, trocar o responsável |
| Follow-up → Indicadores | Agendados, enviados, entregues, respostas, conversões, falhas, opt-outs |
| Follow-up → Configuração | Ligar envios, dias, horário, limites, prazo de atribuição |
| Ficha do lead e do cliente | Incluir em follow-up e ver o histórico |
| Representante → Follow-ups | Os próprios contatos: aprovar, pausar, cancelar, registrar resultado |

## Padrões adotados para as decisões pendentes (seção 17)

| Pergunta | Padrão | Onde muda |
|---|---|---|
| Dias e horários | Segunda a sexta, 9h–18h, fuso da loja | Configuração |
| Aprovação do vendedor | Por automação, ligada ao criar | Automação |
| Limite de tentativas | 4 por contato em 30 dias, com 20 h entre elas | Configuração |
| Conversão | Pedido aprovado ou venda registrada, até 7 dias após uma mensagem | Prazo na Configuração |
| Ciclo de recompra | Mediana dos intervalos de cada cliente, com ao menos 3 compras | Fixo |

## Limites desta versão

- Não há orçamento no sistema: **Orçamento enviado** é marcado manualmente, pela ficha.
- Representante não conversa pelo CRM (continua pelo link do WhatsApp); resposta dele por fora não pausa a cadência.
- Owner e Manager da especificação correspondem ao perfil Administrador.
- Filtros de segmento, cidade, produto e estágio dependem do lead; cliente sem lead fica de fora quando há filtro.
- A recompra considera o cliente, não a categoria de produto.

## Evidências dos critérios de aceite

| Critério | Verificado em |
|---|---|
| Criar, editar, ativar, pausar, arquivar | teste no navegador; `supabase/tests/22_follow_up.sql` |
| Agendamento persistente e horário | 22: próxima etapa agendada; fora do horário reagenda |
| Resposta pausa · mensagem manual pausa · opt-out bloqueia | 22 |
| Compra encerra e conta conversão | 22 |
| Janela fechada sem modelo bloqueia | 22 |
| Recompra só com histórico real | 22 |
| Sem duplicidade; falhas registradas; repetição só em falha passageira | 22 |
| Permissões e isolamento entre lojas | 22 |
| Teste sem envio real; envios desligados | 22 e navegador |
| Desktop e celular | navegador |

## Para começar a enviar

1. Ter um modelo aprovado pela Meta para cada fluxo que for usar.
2. Revisar e ativar as automações.
3. Só então ligar os envios em Follow-up → Configuração.

Antes de ligar, validar textos, base legal e aviso de privacidade (LGPD e política da Meta).

Desfazer: `select cron.unschedule('follow-up');` e `supabase/rollback/20261013000038_rollback.sql`.
