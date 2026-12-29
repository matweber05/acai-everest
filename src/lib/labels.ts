import type { SaleChannel, Direction, ItemType, MemberRole, MovementReason, PaymentMethod, PurchaseStatus, SaleStatus, StockMode, StockStatus, ExpenseCategory } from '@/types/db';

export const ITEM_TYPE_LABEL: Record<ItemType, string> = {
  resale: 'Produto para revenda',
  ingredient: 'Ingrediente / matéria-prima',
  packaging: 'Embalagem',
  consumable: 'Material de consumo',
  finished: 'Produto acabado',
};

export const STOCK_MODE_LABEL: Record<StockMode, string> = {
  stock: 'Estoque próprio',
  recipe: 'Baixa pela ficha técnica',
};

export const REASON_LABEL: Record<MovementReason, string> = {
  purchase: 'Compra',
  manual_entry: 'Entrada manual',
  initial_stock: 'Estoque inicial',
  return_in: 'Devolução de cliente',
  sale: 'Venda',
  internal_use: 'Consumo interno',
  loss: 'Perda',
  expired: 'Produto vencido',
  damage: 'Avaria',
  return_out: 'Devolução ao fornecedor',
  inventory_adjustment: 'Ajuste de inventário',
  reversal: 'Estorno',
  sale_cancel: 'Cancelamento de venda',
  purchase_cancel: 'Cancelamento de compra',
};

export const ENTRY_REASONS: MovementReason[] = ['manual_entry', 'initial_stock', 'return_in'];
export const EXIT_REASONS: MovementReason[] = ['sale', 'internal_use', 'loss', 'expired', 'damage', 'return_out', 'inventory_adjustment'];

export const DIRECTION_LABEL: Record<Direction, string> = { in: 'Entrada', out: 'Saída' };

export const PAYMENT_LABEL: Record<PaymentMethod, string> = {
  cash: 'Dinheiro', pix: 'Pix', debit: 'Cartão de débito', credit: 'Cartão de crédito', app: "App's", invoiced: 'Faturado', transfer: 'Transferência', other: 'Outros',
};

export const CHANNEL_LABEL: Record<SaleChannel, string> = {
  balcao: 'Balcão', indicacao: 'Indicação', revenda: 'Revenda', ifood: 'iFood', '99food': '99Food', keeta: 'Keeta',
};
/** Rótulo tolerante: canais desconhecidos (ex.: integrações futuras) aparecem como estão. */
export const channelLabel = (c: string) => CHANNEL_LABEL[c as SaleChannel] ?? c;
/** Canais de aplicativo: o cliente paga à plataforma, que repassa à loja depois. */
export const APP_CHANNELS = ['ifood', '99food', 'keeta'] as const;
export const isAppChannel = (c: string) => (APP_CHANNELS as readonly string[]).includes(c);

export const PURCHASE_STATUS_LABEL: Record<PurchaseStatus, string> = { draft: 'Rascunho', received: 'Recebida', cancelled: 'Cancelada' };
export const SALE_STATUS_LABEL: Record<SaleStatus, string> = { confirmed: 'Confirmada', cancelled: 'Cancelada' };
export const ROLE_LABEL: Record<MemberRole, string> = { admin: 'Administrador(a)', operator: 'Operador(a)', representative: 'Representante' };

export const STOCK_STATUS_LABEL: Record<StockStatus, string> = {
  ok: 'Normal', low: 'Abaixo do mínimo', out: 'Sem estoque', over: 'Acima do máximo', recipe: 'Ficha técnica',
};

export const EXPENSE_CATEGORY_LABEL: Record<ExpenseCategory, string> = {
  rent: 'Aluguel', payroll: 'Salários e encargos', utilities: 'Energia, água e gás', internet: 'Internet e telefone', taxes: 'Impostos',
  marketing: 'Marketing', maintenance: 'Manutenção', equipment: 'Equipamentos', fees: 'Taxas e tarifas bancárias', other: 'Outras',
};

export const LEAD_STATUS_LABEL = { new: 'Novo', contacted: 'Contato realizado', qualified: 'Em negociação', waiting: 'Aguardando retorno', won: 'Convertido', lost: 'Perdido' } as const;
export const LEAD_ORIGIN_LABEL = { landing: 'Site', admin: 'Cadastro do administrador', representative: 'Cadastro do representante', whatsapp: 'WhatsApp' } as const;
export const ORDER_STATUS_LABEL = {
  DRAFT: 'Rascunho', PENDING_APPROVAL: 'Aguardando aprovação', NEEDS_REVISION: 'Precisa de ajustes', APPROVED: 'Aprovado', REJECTED: 'Rejeitado',
  PROCESSING: 'Em processamento', SHIPPED: 'Enviado', DELIVERED: 'Entregue', CANCELLED: 'Cancelado',
} as const;
export const ORDER_ACTION_LABEL: Record<string, string> = {
  created: 'Pedido criado', edited: 'Pedido alterado', submitted: 'Enviado para aprovação', approved: 'Aprovado', rejected: 'Rejeitado',
  revision_requested: 'Ajustes solicitados', converted: 'Convertido em venda', shipped: 'Enviado ao cliente', delivered: 'Entregue', cancelled: 'Cancelado',
};
export const REP_STATUS_LABEL = { active: 'Ativo', pending: 'Aguardando cadastro', inactive: 'Inativo' } as const;
export const LEAD_SEGMENT_LABEL = { acaiteria: 'Açaiteria', sorveteria: 'Sorveteria', restaurante: 'Restaurante', lanchonete: 'Lanchonete', mercado: 'Mercado', cafeteria: 'Cafeteria', distribuidor: 'Distribuidor/revendedor', outro: 'Outro' } as const;
export const LEAD_VOLUME_LABEL = { up_to_50: 'Até 50 kg/mês', '50_to_100': '50 a 100 kg/mês', '100_to_300': '100 a 300 kg/mês', '300_to_500': '300 a 500 kg/mês', over_500: 'Acima de 500 kg/mês', unknown: 'Ainda não sabe' } as const;
export const LEAD_HAS_BUSINESS_LABEL = { operating: 'Já tem estabelecimento funcionando', planning: 'Planejando abrir' } as const;

export const QUALIFICATION_LABEL = { in_progress: 'Em andamento', qualified: 'Qualificado', needs_human: 'Atendimento humano', incomplete: 'Incompleto' } as const;
export const QUALIFICATION_TONE = { in_progress: 'info', qualified: 'success', needs_human: 'warning', incomplete: 'neutral' } as const;
export const PRODUCT_INTEREST_LABEL = { acai_sorvetes: 'Açaí e sorvetes', batatas: 'Batatas congeladas', salgados: 'Coxinhas e salgados', polpas: 'Polpas de frutas', outros: 'Outros congelados', catalogo: 'Conhecendo o catálogo' } as const;
export const PURCHASE_RANGE_LABEL = { up_to_500: 'Até R$ 500', '500_1500': 'R$ 500–1.500', '1500_3000': 'R$ 1.500–3.000', '3000_5000': 'R$ 3.000–5.000', over_5000: 'Acima de R$ 5.000', unknown: 'Ainda não sabe' } as const;
export const PURCHASE_FREQUENCY_LABEL = { weekly: 'Toda semana', biweekly: 'A cada 15 dias', monthly: 'Uma vez por mês', occasional: 'Compra eventual', starting: 'Começando o negócio', unknown: 'Não informada' } as const;
export const WA_SOURCE_LABEL = { organic: 'WhatsApp orgânico', meta_ads: 'Anúncio da Meta', referral: 'Publicação (referral)', manual: 'Iniciada pela equipe', site: 'Formulário do site' } as const;
