# Inteligência Comercial

Fila de clientes que precisam de atenção, com o motivo, os números e o próximo passo. O sistema só recomenda: **nenhuma mensagem é enviada automaticamente**.

## Como a especificação foi ligada ao sistema (auditoria)

| Conceito da especificação | No sistema |
|---|---|
| Compra confirmada | `sales.status = 'confirmed'` com cliente, em qualquer canal, pelo valor líquido de devoluções (`total − returned_amount`). Venda devolvida por inteiro não conta. |
| Pedido | `orders`. Não é compra: só conta depois de convertido em venda. |
| Orçamento | **Não existia.** Criado o registro simples `sales_quotes`, lançado à mão. |
| Vendedor / responsável | `customers.representative_id`, lido na hora (a transferência de carteira já é auditada). |
| Manager / Owner | Perfis `admin` e `operator`. Não há perfil de administrador global do SaaS para esta área. |
| Cliente inativo ou bloqueado | `customers.active = false` (não há campo de bloqueio). |
| Opt-out | `whatsapp_conversations.opted_out_at`: o alerta aparece com o aviso. |
| Tarefas | **Não havia módulo.** Cada alerta aberto tem uma próxima ação (data e descrição). |
| Registrar contato | `commercial_activities` (tipo `note`), aparece na ficha do cliente. |
| WhatsApp | O botão existente de abrir conversa (administrador e representante; o operador não tem o chat). |
| Valores | `numeric(14,2)`, o padrão do banco. |

## Regras

| Alerta | Quando | Prioridade |
|---|---|---|
| Sem comprar | última compra há 30 dias ou mais | média |
| Recompra | ao menos 3 intervalos (dias com compra distintos); previsão = última compra + mediana; avisa 3 dias antes | média; alta se passou mais de 3 dias da previsão |
| Queda | últimos 30 dias × 30 anteriores: valor, número de compras ou quantidade caem mais de 25%; 2 compras no período anterior e 1 no atual | média; alta a partir de 50% |
| Aumento | valor ou quantidade sobem mais de 25%; 2 compras no atual e 1 no anterior; não há queda ao mesmo tempo | oportunidade |
| Orçamento | em aberto há 2 dias úteis (seg–sex, sem feriados) | média; alta a partir de R$ 1.000 |

A quantidade só decide quando o cliente comprou uma única unidade de medida (kg, un e L não se somam). Ordem da fila: prioridade, tarefas vencidas ou de hoje, mais dias sem comprar ou sem resposta.

### Ciclo do alerta

Novo → visualizado → em andamento → tratado ou dispensado (motivo obrigatório). Quando a condição deixa de existir, fica **resolvido automaticamente**.

- Há no máximo um alerta aberto por condição (índice único); rodar a geração várias vezes não duplica.
- Tratado ou dispensado não volta: em "sem comprar" e "recompra", até haver compra nova; em queda e aumento, por um período (30 dias); em orçamento, nunca.
- Orçamento respondido, aceito, recusado ou cancelado sai na hora. Vencido expira na próxima atualização.

## Configuração

**Inteligência Comercial → Regras** (administrador): todos os limites acima, por loja, além do prazo para a 1ª ação (2 dias) e da janela de venda associada (14 dias).

- **Simular** mostra o que seria gerado, sem gravar.
- **Atualizar agora** gera e resolve os alertas.
- **Atualização automática** nasce **desligada**. Ligada, recalcula o cliente a cada venda, cancelamento ou devolução. A rotina diária exige rodar `supabase/sales_intelligence_cron.sql`.

## Segurança

Tabelas com RLS e sem grants: tudo passa por funções. `intel_*` equipe, `admin_intel_*` administrador, `rep_intel_*` representante (só a carteira atual). Visualizar, agir, tratar e dispensar ficam em `sales_opportunity_events`.

## Métricas

Alertas por tipo, 1ª ação dentro do prazo, tempo médio até a 1ª ação, alertas com venda nos N dias seguintes, vendas até N dias depois de um alerta tratado (cada venda uma vez), dispensas por motivo e abertos por vendedor. **Venda posterior não é venda causada pelo alerta.**

## Publicação

Em 01/01/2027 os passos 1 a 3 foram feitos. Os passos 4 e 5 estão pendentes.

1. Backup e ensaio numa cópia restaurada.
2. Aplicar `supabase/migrations/20261013000047_inteligencia_comercial.sql` por SQL, numa transação (nunca `db push`). Volta: `supabase/rollback/20261013000047_rollback.sql`.
3. Publicar o site (push na `main`).
4. Na tela: Simular, conferir com a equipe, ajustar limites, Atualizar agora.
5. Só depois, se aprovado: ligar a atualização automática e o agendador.

## Decisões a validar com o uso

- Base pequena gera queda com facilidade (de 2 compras para 1 já é −50%, prioridade alta).
- Clientes novos podem aparecer como "aumento", porque o período anterior está incompleto.
- Sazonalidade e cliente pausado: não há campo; hoje se dispensa o alerta com o motivo.
- Limite de inatividade por segmento ou categoria.
- Feriados no prazo do orçamento.
- Resposta no WhatsApp não fecha o orçamento sozinha; a situação é marcada à mão.
- O follow-up "Orçamento enviado" continua separado do registro de orçamentos.
- Venda não fecha orçamento automaticamente.
