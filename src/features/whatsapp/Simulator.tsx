import { useState, type FormEvent } from 'react';
import { Send, Trash2 } from 'lucide-react';
import { toast } from 'sonner';
import { useRpc, useWaConversation } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { Button } from '@/components/ui/button';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { Field, Input, Switch } from '@/components/ui/form';
import type { WaConversationRow } from '@/types/db';
import { Bubbles } from './ConversationView';

/** Conversa de teste: mesmo motor do WhatsApp, sem enviar nada à Meta. */
export function Simulator({ storeId, conversations }: { storeId: string; conversations: WaConversationRow[] }) {
  const [phone, setPhone] = useState('11 90000-0000');
  const [fromAd, setFromAd] = useState(false);
  const [text, setText] = useState('');
  const simulate = useRpc<Record<string, unknown>, { conversation_id: string }>('admin_wa_simulate');
  const clear = useRpc<Record<string, unknown>, number>('admin_wa_clear_tests');
  const digits = phone.replace(/\D/g, '');
  const current = conversations.find((c) => c.is_test && c.wa_id.endsWith(digits.slice(-8)) && c.wa_id.slice(2, 4) === digits.slice(0, 2));
  const { data } = useWaConversation(storeId, current?.id);
  const last = data?.messages[data.messages.length - 1];
  const options = last?.direction === 'out' ? last.payload?.options : undefined;

  const say = (body: string, replyId: string | null = null) => simulate
    .mutateAsync({ p_store: storeId, p_phone: phone, p_text: body, p_reply_id: replyId, p_from_ad: fromAd })
    .then(() => setText('')).catch((e) => toast.error(errorMessage(e)));
  const onSubmit = (e: FormEvent) => { e.preventDefault(); if (text.trim()) say(text); };

  return (
    <Card>
      <CardHeader title="Simulador" description="Você escreve como se fosse o contato. Nada é enviado; os leads ficam marcados como Teste." />
      <CardBody className="space-y-4">
        <div className="flex flex-col gap-3 sm:flex-row sm:items-end sm:justify-between">
          <Field label="Telefone do contato de teste" className="sm:w-60">{(a) => <Input {...a} inputMode="tel" value={phone} onChange={(e) => setPhone(e.target.value)} />}</Field>
          <Switch checked={fromAd} onChange={setFromAd} label="Veio de um anúncio" />
          <Button variant="secondary" loading={clear.isPending} disabled={!conversations.some((c) => c.is_test)}
            onClick={() => clear.mutateAsync({ p_store: storeId }).then(() => toast.success('Testes apagados.')).catch((e) => toast.error(errorMessage(e)))}>
            <Trash2 className="h-4 w-4" />Apagar testes
          </Button>
        </div>
        <div className="max-h-[28rem] min-h-[10rem] overflow-y-auto rounded-xl border border-line p-3">
          {data && current ? <Bubbles messages={data.messages} /> : <p className="py-8 text-center text-sm text-ink-muted">Envie “oi” para começar.</p>}
        </div>
        {options && (
          <div className="flex flex-wrap gap-2">
            {options.map((o) => <Button key={o.id} variant="secondary" size="sm" onClick={() => say(o.title, o.id)}>{o.title}</Button>)}
          </div>
        )}
        <form onSubmit={onSubmit} className="flex gap-2">
          <Input value={text} maxLength={1000} onChange={(e) => setText(e.target.value)} aria-label="Mensagem do contato" placeholder="Mensagem do contato" />
          <Button type="submit" loading={simulate.isPending} disabled={!text.trim()}><Send className="h-4 w-4" />Enviar</Button>
        </form>
      </CardBody>
    </Card>
  );
}
