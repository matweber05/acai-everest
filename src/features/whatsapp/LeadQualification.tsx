import { useWaOverview } from '@/lib/api';
import { formatDateTime } from '@/lib/format';
import { PRODUCT_INTEREST_LABEL, PURCHASE_FREQUENCY_LABEL, PURCHASE_RANGE_LABEL, QUALIFICATION_LABEL } from '@/lib/labels';
import type { B2BLead } from '@/types/db';
import { chatTitle } from './chatTitle';
import { ConversationView } from './ConversationView';

/** Respostas da pré-qualificação e a conversa, dentro do lead. */
export function LeadQualification({ lead }: { lead: B2BLead }) {
  const storeId = lead.store_id ?? '';
  const { data } = useWaOverview(storeId);
  const conversation = data?.conversations.find((c) => c.lead_id === lead.id);
  const rows: [string, string | null | undefined][] = [
    ['Qualificação', lead.qualification_status && QUALIFICATION_LABEL[lead.qualification_status]],
    ['Produtos de interesse', lead.interested_products?.map((x) => PRODUCT_INTEREST_LABEL[x]).join(', ')],
    ['Compra mensal (faixa declarada)', lead.monthly_purchase_range && PURCHASE_RANGE_LABEL[lead.monthly_purchase_range]],
    ['Frequência', lead.purchase_frequency && PURCHASE_FREQUENCY_LABEL[lead.purchase_frequency]],
    ['Telefone (E.164)', lead.phone_e164],
    ['Consentimento', lead.consent_at && `${formatDateTime(lead.consent_at)} · aviso ${lead.consent_version}`],
  ];
  return (
    <section className="space-y-3 border-t border-line pt-4" aria-label="Pré-qualificação">
      <h3 className="text-sm font-semibold">Pré-qualificação pelo WhatsApp</h3>
      <dl className="grid gap-4 sm:grid-cols-2">
        {rows.map(([label, value]) => (
          <div key={label}><dt className="text-[12px] font-medium text-ink-muted">{label}</dt><dd className="mt-0.5 break-words text-sm">{value || '—'}</dd></div>
        ))}
      </dl>
      {conversation && (
        <div className="flex h-[32rem] overflow-hidden rounded-xl border border-line">
          <ConversationView storeId={storeId} id={conversation.id} title={chatTitle(conversation)} />
        </div>
      )}
    </section>
  );
}
