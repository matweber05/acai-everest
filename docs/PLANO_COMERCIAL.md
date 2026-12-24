# Plano de execução — Módulo Comercial e Representantes

Inspeção feita em 24/12/2026 sobre a `main` (commit `0f076d1`). Nenhum código, migration ou dado foi alterado.

## 1. Estado atual

| Área | O que existe | Onde |
|---|---|---|
| Perfis | enum `member_role` = `admin`, `operator`; vínculo em `store_members` (um papel por loja); convite por e-mail | migrations 001–003 |
| Permissões | RLS em todas as tabelas; escrita sensível só por funções `security definer` | migrations 002, 003 |
| Leads | `b2b_leads` sem `store_id`; acesso só pelas funções `list_/update_/convert_b2b_lead`; lista e Kanban | 017–019, `src/features/leads` |
| Conversão | `convert_b2b_lead` cria ou reaproveita o cliente pelo CPF/CNPJ, numa transação | 019 |
| Vendas | `create_sale`: transacional, idempotente, baixa estoque (inclusive ficha técnica), aceita cliente e vencimento | 010 (versão vigente) |
| Testes | `npm test` (22 passam); `npm run test:db` rodado num PostgreSQL 15 temporário, sem erros na saída | `supabase/tests` |
| Produção | 1 loja, 2 membros ativos, 1 lead; RLS ligado em todas as tabelas; papéis e tabelas conferem com o repositório | consulta somente leitura |

## 2. Achados que mudam a ordem do trabalho

1. **Criar o papel `representative` sem outras mudanças daria a ele acesso de operador.** As políticas usam `is_store_member()` e as funções usam `_require_role(loja)`, que aceitam qualquer membro ativo. Um representante leria estoque, custos, vendas e clientes e poderia chamar `create_sale`. O bloqueio precisa ir ao ar junto com o papel.
2. **`invite_member` sobrescreve o papel** de quem já é membro (`on conflict do update`). Convidar um admin como representante o rebaixaria.
3. **Leads são globais:** qualquer admin de qualquer loja vê todos.
4. **O cadastro manual de lead não cabe na tabela atual:** e-mail, segmento, cidade, UF, volume e `consent_at` são obrigatórios, pensados para a landing page.
5. **A deduplicação da landing page** (24 h por WhatsApp/e-mail) passaria a descartar em silêncio um envio do site se o mesmo contato tivesse sido lançado à mão.
6. **Os status de lead diferem da spec** e falta "Aguardando retorno".
7. **Não há tabela de preços nem regra de desconto:** só `products.sale_price`.
8. **O histórico de migrations de produção está vazio** (foram aplicadas pelo SQL Editor). `supabase db push` tentaria reaplicar tudo.

## 3. Desenho proposto

**Isolamento (correção central).** `is_store_member()` passa a significar equipe interna (admin e operador) e `_require_role()` passa a recusar representante. Com isso, políticas e funções existentes ficam fechadas para ele sem reescrever uma a uma. O representante **não recebe SELECT direto** em tabelas de negócio: tudo passa por funções `rep_*` que devolvem só as colunas permitidas (sem custo, estoque, taxas ou dados de terceiros).

**Representantes.** Nova tabela `representatives (id, store_id, user_id nulo até aceitar o convite, name, email, phone, created_at)`. Ativo/inativo continua em `store_members.active`. As referências usam chave composta `(representative_id, store_id)`, o que impede vínculo entre lojas.

**Leads.** Colunas `store_id`, `representative_id`, `assigned_at`, `assigned_by`, `origin` (`landing`, `admin`, `representative`). Obrigatoriedade e consentimento continuam exigidos apenas para `origin = 'landing'`. A assinatura de `submit_b2b_lead` não muda; o lead do site recebe a loja por valor padrão. Status: mantém os códigos `new`, `contacted`, `qualified` (rótulo "Em negociação"), `won`, `lost` e acrescenta `waiting`.

**Clientes.** Colunas `representative_id` e `lead_id`, alteráveis só por funções de admin. A conversão grava responsável, origem, data e usuário. Se o documento já pertence a cliente de outro representante, avisa que existe, sem mostrar dados nem vincular.

**Pedidos.** `orders`, `order_items`, `order_approvals` (só inserção).
- Preço, subtotal e total são calculados no banco; o valor enviado pelo navegador é ignorado.
- Aprovar **não** movimenta estoque: confere preços e disponibilidade e registra a decisão.
- Converter é um passo separado, `convert_order_to_sale`, que trava o pedido e chama o `create_sale` existente (canal `revenda`), usando o id do pedido como chave de idempotência e `converted_sale_id` único. Se a venda falhar, nada muda.
- Cancelar a venda gerada muda o pedido para `CANCELLED` por gatilho.

**Histórico e avisos.** `commercial_activities` (só inserção) para status, atribuições, transferências, conversões e observações. `notifications` com RLS por usuário.

## 4. Migrations e arquivos

Cada migration tem rollback em `supabase/rollback/` e teste em `supabase/tests/`. `setup_completo.sql` e `run.sh` são atualizados junto.

| Etapa | Migration | Testes | Frontend |
|---|---|---|---|
| 1. Fundação | `020_role_representative` (só o `alter type`, que exige transação própria); `021_isolation` (seção 3 e trava no `invite_member`); `022_representatives`; `023_leads_owner` (colunas, `store_id`, fim do acesso entre lojas) | `08_representative_isolation.sql` | `types/db.ts`, `AuthContext`, `App.tsx` (rotas por papel), `AppLayout` (menus, barra de ações, navegação inferior), `labels.ts` |
| 2. Gestão comercial | `024_leads_workflow` (atribuição, cadastro manual, status, atividades); `025_customer_owner` (carteira, conversão, transferência; recria `v_customer_summary`) | `09_leads_wallet.sql` | novas `features/representatives`, `features/rep/leads`, `features/rep/wallet`; ajustes em `LeadsPage`, `ConvertLeadDialog`, `CustomersPage`, `api.ts` |
| 3. Pedidos | `026_orders`; `027_order_approval_and_conversion` | `10_orders.sql`, concorrência de aprovação e conversão em `02_concurrency.sh` | `features/orders` (fila do admin, detalhe), `features/rep/orders` |
| 4. Indicadores | `028_commercial_dashboards`; `029_notifications` | `11_dashboards.sql` | dashboards do representante e comercial do admin, sino de notificações |

Dependências: 1 → 2 → 3 → 4. Não há pacote npm novo (Recharts já cobre os gráficos).

Ao fim de cada etapa: `npm run typecheck`, `npm test`, `npm run test:db` e conferência no navegador com um usuário de cada papel.

## 5. Implantação em produção

1. Exportar um backup.
2. Regularizar o histórico: `supabase migration repair --status applied` para 001–014 e 017–019, depois de conferir o schema. Alternativa: continuar aplicando pelo SQL Editor.
3. Aplicar as migrations da etapa, na ordem, e só então publicar o frontend.
4. Só convidar representantes depois que a etapa 1 estiver em produção.

Nada disso será feito sem a sua autorização.

## 6. Decisões em aberto (com o padrão que vou adotar)

| # | Questão | Padrão proposto |
|---|---|---|
| 1 | De que loja são os leads da landing page? | Da loja única atual, gravada como loja padrão |
| 2 | Que preço e desconto o representante usa? | `sale_price` do cadastro, sem edição; desconto máximo por loja, começando em 0% |
| 3 | Que produtos ele vê? | Ativos, com preço, dos tipos "produto acabado" e "revenda"; sem estoque nem custo |
| 4 | O que o operador faz com pedidos? | Vê os aprovados, converte em venda e atualiza envio e entrega; não aprova |
| 5 | Venda direta (sem pedido) a cliente de representante conta para ele? | Sim, em "vendas efetivadas", gravando o representante na venda |
| 6 | Representante vê se o cliente está em atraso? | Não (dado financeiro) |
