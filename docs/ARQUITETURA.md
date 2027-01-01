# Arquitetura — Açaí Everest

## Visão geral

```
Computador (navegador) ──► React + TypeScript (Vite) ──► Supabase
                        │     React Query (cache)            ├─ Auth (e-mail/senha)
                        │     React Hook Form + Zod          ├─ PostgREST (tabelas/views com RLS)
                        │                                    ├─ Funções RPC transacionais (estoque)
                        │                                    └─ Storage (logo da loja)
```

- O navegador usa **apenas a chave anon** + o token (JWT) do usuário logado.
- **Leituras**: tabelas e views (`v_stock_position`, `v_lots`, `v_movements`) protegidas por **RLS**; as views usam `security_invoker`, então respeitam o RLS de quem consulta.
- **Escritas de estoque, compras, vendas e inventário**: somente por funções `security definer` que (1) conferem o perfil na loja, (2) validam os dados, (3) executam tudo numa única transação. O cliente não tem permissão de `INSERT/UPDATE` nessas tabelas.
- **Cadastros** (produtos, categorias, unidades, fornecedores, fichas): escrita direta pelo PostgREST, permitida pelo RLS apenas para administradores; gatilhos validam que as referências pertencem à mesma loja e registram auditoria.

## Multi-loja

Toda tabela de negócio tem `store_id`. `store_members(store_id, user_id, role, active)` define quem acessa o quê. As funções `is_store_member()` / `is_store_admin()` são usadas por todas as políticas. Para abrir uma 2ª unidade, um administrador chama `create_store` (o app já tem seletor de loja na barra lateral quando há mais de uma).

## Perfil representante

`representative` é um membro de `store_members` que **não é equipe interna**: `is_store_member()` e `_require_role()` o recusam, então ele não lê tabelas nem executa as funções da loja. O que ele puder ver deve vir de funções próprias que devolvam só as colunas permitidas. Toda função nova exposta a `authenticated` precisa ser classificada em `supabase/tests/08_representative_isolation.sql`, que falha se não for.

Os dados comerciais ficam em `representatives` (criado automaticamente quando alguém recebe o perfil). Cada lead pertence a uma loja; os do site vão para a marcada em `stores.receives_site_leads`.

Funções `admin_*` exigem administrador da loja; `rep_*` exigem representante ativo e devolvem só o que é dele. `sales.representative_id` é gravado por gatilho a partir do cliente. `commercial_activities` guarda o histórico de leads e transferências e só é lida por funções.

### Pedidos

`orders` é uma solicitação, não uma venda. Situações: rascunho → aguardando aprovação → aprovado → em processamento → enviado → entregue (mais ajustes, rejeitado e cancelado). Só `staff_convert_order` gera venda, chamando `create_sale` na mesma transação; a repetição é protegida pela trava do pedido e por `converted_sale_id`. Cancelar a venda cancela o pedido. `order_approvals` registra cada passo. O administrador emite pedido sem aprovação (`admin_create_order`, botão **Novo pedido** em Pedidos e **Fazer novo pedido** na conversa do WhatsApp): ele nasce aprovado, com o representante do cliente, se houver.

### Indicadores e notificações

`_commercial_metrics` calcula os números do representante (`rep_dashboard`, sempre o próprio) e do administrador (`admin_commercial_dashboard`). Pedidos e vendas efetivadas são somados separadamente: pedido pendente nunca é faturamento. `notifications` é preenchida por gatilhos; o RLS deixa cada pessoa ler e marcar só as suas.

## WhatsApp

Pré-qualificação de leads pela Cloud API: motor no banco, duas Edge Functions finas. Ver [`WHATSAPP.md`](WHATSAPP.md).

Follow-up automático: cadências no banco, chamadas a cada minuto pela função `followup-worker`. Ver [`FOLLOW_UP.md`](FOLLOW_UP.md).

## Inteligência Comercial

Alertas calculados no banco a partir das vendas confirmadas e dos orçamentos registrados. Ver [`INTELIGENCIA_COMERCIAL.md`](INTELIGENCIA_COMERCIAL.md).

## Modelo de estoque

| Item | Modelo | Como baixa |
|---|---|---|
| Ingredientes, embalagens, consumo, revenda | `stock_mode = 'stock'` | Movimentações próprias |
| Produto acabado comprado/produzido pronto | `stock_mode = 'stock'` | Movimentações próprias |
| Produto acabado montado na hora (ex.: copo de açaí) | `stock_mode = 'recipe'` | **Não tem saldo**; cada venda baixa os ingredientes da ficha técnica |

Assim nunca há baixa dupla (produto + ingredientes) da mesma saída física. Um produto por ficha não pode receber entradas nem ser ingrediente de outra ficha.

### Como o saldo é calculado

```
saldo(produto) = Σ quantidade (entradas) − Σ quantidade (saídas)      ← em stock_movements
```

`stock_balances` guarda esse resultado como cache, atualizado na **mesma transação** que grava a movimentação (função `_apply_movement`). Conferência: `check_stock_integrity(loja)` compara cache × soma real; `rebuild_stock_balances(loja)` reprocessa todas as movimentações (saldo, custo médio e lotes). Ambos estão em **Configurações → Dados e auditoria**.

### Custo

Custo médio ponderado móvel. Entradas entram pelo custo informado (compras: com rateio proporcional de frete e desconto). Saídas saem pelo custo médio do momento, que fica gravado na movimentação. Logo:

- Valor do estoque = Σ(entradas × custo) − Σ(saídas × custo gravado) — usado também na “evolução do valor do estoque”.
- CMV de uma venda = soma do custo das saídas que ela gerou.
- Se um item não tem custo (> 0), a venda é marcada `cost_complete = false` e a **margem não é exibida** (evita margem falsa).

### Lotes e validade (FEFO)

Itens com “Controlar lotes/validade” criam um registro em `stock_lots` em cada entrada. Saídas são alocadas por lote (`stock_movement_lots`) na ordem **FEFO** (vence primeiro, sai primeiro) — ou no lote escolhido. **Vendas não consomem lotes vencidos**: o sistema bloqueia e orienta registrar a baixa como “Produto vencido”.

## Regras de consistência

- Quantidade > 0; unidades inteiras (un, pct, cx) não aceitam fração.
- Saída que deixaria saldo negativo é **bloqueada**. Exceção apenas se o administrador ligar “Permitir estoque negativo”; cada ocorrência é marcada na movimentação e registrada em `audit_logs`.
- Movimentações são **imutáveis** (gatilho bloqueia UPDATE/DELETE, inclusive para o superusuário).
- Compra em rascunho não mexe no estoque; o recebimento acontece uma única vez.
- Datas futuras são rejeitadas.

## Concorrência

Toda operação trava as linhas de `stock_balances` envolvidas com `SELECT … FOR UPDATE`, **sempre em ordem de `product_id`** (evita deadlock). Duas vendas simultâneas do último item: a segunda espera a primeira terminar, relê o saldo e recebe “Estoque insuficiente”. Compras/vendas/inventários travam também a própria linha do documento (impede recebimento ou cancelamento duplo). Testado em `supabase/tests/02_concurrency.sh`.

## Idempotência (clique duplo / rede instável)

Cada formulário gera um `request_id` (UUID) ao abrir. As funções guardam o resultado em `operation_requests(store_id, request_id)` sob um *advisory lock*. Reenvios com o mesmo id devolvem o mesmo resultado **sem** nova movimentação. Os botões também ficam desabilitados durante o envio.

## Estornos

- **Movimentação avulsa** (`reverse_movement`, admin): cria a movimentação oposta, mesma quantidade e mesmo custo, ligada à original (`reverses_movement_id` ↔ `reversed_by_movement_id`). Não estorna estorno nem estorna duas vezes. Estorno de entrada com lote só é possível se o lote ainda estiver intacto.
- **Venda** (`cancel_sale`, admin): estorna todas as saídas da venda (devolvendo aos mesmos lotes); a venda fica “Cancelada” com motivo, usuário e data.
- **Compra recebida** (`cancel_purchase`, admin): estorna as entradas, se os itens ainda estiverem em estoque.
- **Inventário**: cada diferença vira um ajuste (`inventory_adjustment`) com quantidade teórica, contada, diferença, motivo, responsável e data.

## Clientes (revenda)

`customers` guarda PF/PJ (nome ou razão social, CPF/CNPJ, endereço, e-mail, telefone fixo e celular, site na PJ). O **código de 4 dígitos (1000–9999)** é sorteado pelo banco ao inserir (gatilho com *advisory lock*, único por loja) e não pode ser alterado pelo app. O pedido de um cliente é uma **venda** com `sales.customer_id`: baixa estoque, grava CMV e é cancelado por estorno como qualquer venda; o canal `revenda` exige cliente. `v_customer_summary` traz pedidos, total comprado, ticket médio e último pedido (só vendas confirmadas). Qualquer membro cadastra/edita clientes; só admin exclui, e cliente com pedidos só pode ser inativado.

### Dia de pagamento e alertas

`customers.payment_day` (1–31) sugere o **vencimento** (`sales.due_date`) de cada pedido do cliente, que pode ser ajustado ao lançar. Pedido confirmado com vencimento e sem `paid_at` aparece em `v_receivables` e é alertado: **atrasado**, **vence hoje** ou **nos próximos 7 dias** (card no Dashboard; contador de atrasados/hoje no menu Clientes). Cancelar a venda tira o pedido dos recebíveis.

### Recebimentos

`sale_receipts` é a fonte única do dinheiro recebido; `sales.received_amount` e `paid_at` são calculados por gatilho. Venda **sem vencimento** ganha um recebimento integral ao ser criada. Venda com vencimento aceita várias parcelas (`register_sale_receipt`, admin ou operador). O **estorno** (`reverse_sale_receipt`, só admin) grava uma linha negativa ligada à original, sem apagar nada; estornar uma venda à vista exige cliente e novo vencimento. Cancelar a venda estorna o que foi recebido. A receber e vencido usam o saldo (`total − received_amount`).

## Comissões

- `commission_policies`: versionada, nunca editada. Padrão 15% (primeira compra), 8% (recompra), 12% (reativação após 90 dias). Exceção por representante, inclusive desligar. `admin_save_commission_policy`.
- `sale_commission_terms`: ao criar a venda de um cliente com representante, ficam fixados representante, tipo e percentual. A classificação compara o dia da venda com o da compra anterior. Venda sem essa linha (inclusive as antigas) não gera comissão.
- `commissions`: criada por gatilho a cada recebimento, sobre `(total − custo)` proporcional. A conta é acumulada, para as parcelas somarem o valor exato.
- Estorno gera linha negativa. Sem pagamento ao representante, o par fica `REVERSED`; com pagamento, o negativo fica `APPROVED` para compensar.
- Custo incompleto: não gera; fica em `admin_list_commission_pending` até o admin informar o custo (`admin_reprocess_commission`).
- Se a primeira venda de um cliente for cancelada depois, as vendas já registradas mantêm o tipo que tinham.
- Só o admin lê essas tabelas.
- **Aprovação**: vale para todas as linhas pendentes da venda. **Cancelamento**: a venda inteira deixa de gerar comissão, inclusive parcelas futuras; não é possível se algo já foi pago.
- **Pagamento** (`admin_create_commission_payment`): registra um pagamento já feito, limitado ao saldo aprovado; desconta primeiro os débitos e depois as linhas mais antigas, aceitando parcial. Pode ser cancelado, sem apagar.
- O representante vê as próprias em **Meu Desempenho → Minhas comissões** (`rep_get_commission_summary`, `rep_list_commissions`, `rep_list_commission_payments`), identificado por `auth.uid()`. Ele vê o lucro bruto de cada venda, o que permite deduzir o custo.
- Tela **Comissões** (só admin): visão geral, lançamentos com CSV, pagamentos e regras. Uma exceção por representante fixa os três percentuais: mudanças posteriores na loja não se aplicam a ele até remover a exceção.

## Devoluções

`admin_register_return` (só admin) devolve parte de uma venda. A venda original não muda; `returned_amount` abate o que o cliente deve e o que passar do novo total vira reembolso (recebimento negativo). Produtos com estoque próprio podem voltar ao estoque pelo custo gravado; itens de ficha técnica não voltam. A comissão é recalculada e a diferença entra como linha de ajuste (se já foi paga, fica a compensar). Venda com devolução não pode ser cancelada.

O **Financeiro** desconta as devoluções da receita e do custo no período em que ocorreram (os quadros por produto, canal e dia seguem brutos). Dashboard, Relatórios e painéis comerciais ainda mostram o valor vendido, sem descontar devoluções.

## Definições financeiras

- **Receita bruta** = total das vendas confirmadas (já com descontos).
- **CMV** = custo das saídas por venda.
- **Margem bruta** = Receita − CMV (somente com custo completo).
- **Lucro líquido**: não calculado — exigiria despesas, impostos, taxas de cartão etc.

## Datas e fuso

Timestamps em `timestamptz` (UTC no banco); datas de calendário (`date`) para validade e compras. Agrupamentos por dia usam o fuso da loja (padrão `America/Sao_Paulo`). A interface exibe DD/MM/AAAA HH:mm.

## Segurança

- RLS em todas as tabelas; `store_counters` e `operation_requests` inacessíveis ao cliente.
- `anon` não lê nada nem executa funções.
- Operador não consegue: alterar preço/cadastro, configurações, promover-se a admin, ler auditoria, estornar, cancelar.
- Isolamento entre lojas testado (leitura, escrita, RPC, views, perfis).
- Gatilho de cadastro do usuário aplica convites pendentes; somente o **primeiro** usuário do sistema cria a loja inicial.
- Mensagens de erro do banco são em português e sem detalhes técnicos; erros desconhecidos viram mensagem genérica (`src/lib/errors.ts`).

## Futuro

- **PDF**: os relatórios já são definidos de forma declarativa (`REPORTS` em `ReportsPage.tsx`, com colunas e formatos); um exportador PDF pode reutilizar a mesma definição.
- **PDV / delivery**: `sales.channel` e `sales.external_ref` (único por canal) permitem importar pedidos sem duplicar; `create_sale` já aceita esses campos.
