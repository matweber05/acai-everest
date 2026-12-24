# Plano: módulo de comissões

Auditoria (Fase 1) da `main` em `bd37d91` e plano de implementação da SPEC de comissões.

## 1. O que existe hoje

| Assunto | Situação |
|---|---|
| Recebimentos | **Não há tabela.** Venda com vencimento (`sales.due_date`) é marcada como paga ou não paga por `mark_sale_paid` (`paid_at`). Venda sem vencimento conta como recebida na data da venda (`get_financials`). |
| Pagamento parcial | Não existe. |
| Devolução | Não existe. Só o cancelamento da venda inteira (`cancel_sale`), que devolve o estoque. |
| Estorno | Só desmarcar a venda como paga. |
| Custo | `sale_items.cost_total` e `cost_known`, gravados na venda pelo custo médio do estoque. Serve como o snapshot pedido. |
| Representante | `sales.representative_id` é preenchido pelo cliente na inclusão; na conversão de pedido vale o do pedido. |
| Frete de venda | Não existe (só há frete de compra). |
| Permissões | Vendas e baixa: admin e operador. Representante só acessa funções `rep_*`. |

## 2. Modelagem

- **`sale_receipts`** (nova): fonte única dos recebimentos. Valor, data, forma, estorno (linha própria, sem apagar). `paid_at` passa a ser calculado: preenchido quando os recebimentos cobrem o total. `mark_sale_paid`, `v_receivables`, o resumo por cliente e o financeiro passam a usar o saldo.
- **`sale_returns` / `sale_return_items`** (novas): devolução parcial, com retorno ao estoque pelo custo gravado na venda.
- **`commission_policies`**: política versionada, com `representative_id` opcional para exceções. As exceções ficam aqui, e não em colunas de `representatives`, para também terem histórico.
- **`commissions`**: uma linha por recebimento (única) e uma linha negativa por estorno ou devolução. Nada é editado ou apagado.
- **`commission_payments`**, **`commission_payment_items`**, **`commission_events`**: como na SPEC.

A comissão é criada por gatilho no banco, na mesma transação do recebimento. Recebimento e comissão não têm como divergir.

## 3. Regras de cálculo

- Comissão total da venda = `(total − custo) × percentual`.
- Cada recebimento gera a diferença entre o acumulado devido e o já gerado. No exemplo da SPEC: R$ 39,38 + R$ 39,37 = R$ 78,75, sem sobra de centavo.
- Venda com prejuízo gera comissão zero.
- Item sem custo conhecido (`cost_known = false`): não gera comissão; entra numa lista de pendências do admin, que informa o custo com justificativa para calcular. A venda não é alterada.
- Tipo (primeira compra, recompra, reativação) e percentual são fixados na venda.
- Devolução reduz valor e custo dos itens devolvidos. Se a comissão já foi paga, vira saldo negativo, descontado no próximo pagamento.
- Taxas de cartão/app e logística não saem da base.

## 4. Decisões a confirmar

| # | Pergunta | Padrão proposto |
|---|---|---|
| 1 | Venda sem vencimento é recebida na hora? | Sim, como o financeiro já faz. Gera comissão imediatamente. Na tela de conversão de pedido, o vencimento passa a vir preenchido pelo dia combinado do cliente, com aviso quando ficar vazio. |
| 2 | Qual percentual vale se a política mudar entre duas parcelas? | O da data da venda. A SPEC diz "no momento da geração", o que daria percentuais diferentes na mesma venda. |
| 3 | "Primeira compra" considera o histórico anterior ao programa? | Sim. Quem já comprou entra como recompra ou reativação. |
| 4 | Vendas antigas geram comissão? | Não. Só vendas criadas depois da implantação. |
| 5 | Custo de logística por entrega (seção 14) | Fica para depois: hoje não há onde registrar esse dado. |
| 6 | Quem registra recebimento e devolução? | Recebimento: admin e operador. Devolução e estorno: só admin. |

## 5. Etapas

1. **Recebimentos parciais** (sem comissão): tabela, migração das vendas já pagas, telas de baixa e financeiro. É a única etapa que muda o comportamento atual.
2. **Motor de comissão**: políticas, classificação, geração, reversões, testes de cálculo e concorrência.
3. **Devoluções parciais.**
4. **Administração**: configuração, painel, lista, detalhe, aprovação, pagamentos, exportação.
5. **Representante e indicadores.**

Cada etapa leva migration, rollback e testes, é validada localmente e só vai para produção com autorização, após backup.
