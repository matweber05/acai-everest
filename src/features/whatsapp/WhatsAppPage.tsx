import { useState } from 'react';
import { MessageCircle } from 'lucide-react';
import { useSearchParams } from 'react-router-dom';
import { useAuth, useStore } from '@/contexts/AuthContext';
import { useWaOverview } from '@/lib/api';
import { cn } from '@/lib/utils';
import { Badge, type Tone } from '@/components/ui/badge';
import { ErrorState, Segmented, Spinner } from '@/components/ui/misc';
import type { WaOverview } from '@/types/db';
import { AlertSettings } from './AlertSettings';
import { ChatList } from './ChatList';
import { chatTitle } from './chatTitle';
import { ConnectionTab } from './ConnectionTab';
import { ConversationView } from './ConversationView';
import { NewConversationDialog } from './NewConversationDialog';
import { Simulator } from './Simulator';

const STATUS: Record<WaOverview['status'], { label: string; tone: Tone }> = {
  not_connected: { label: 'Não conectado', tone: 'neutral' }, connected: { label: 'Conectado', tone: 'success' }, attention: { label: 'Atenção', tone: 'warning' },
};
type Tab = 'conversas' | 'simulador' | 'configuracao';

export default function WhatsAppPage() {
  const { storeId } = useStore();
  // o representante só conversa: sem situação da conexão, simulador ou configuração
  const { isAdmin } = useAuth();
  const { data, isLoading, error, refetch } = useWaOverview(storeId);
  const [params, setParams] = useSearchParams();
  const [tab, setTab] = useState<Tab>('conversas');
  const [starting, setStarting] = useState(false);
  const openId = params.get('conversa');
  const all = data?.conversations ?? [];
  const open = all.find((c) => c.id === openId);

  return (
    <>
      <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
        <div className="flex flex-wrap items-center gap-2">
          <h1 className="text-[22px] font-bold tracking-tight text-acai-950">WhatsApp</h1>
          {isAdmin && data && <Badge tone={STATUS[data.status].tone}>{STATUS[data.status].label}</Badge>}
          {isAdmin && data && !data.settings.enabled && <Badge>Respostas automáticas desligadas</Badge>}
        </div>
        <div className="flex flex-wrap items-center gap-2">
        <AlertSettings />
        {isAdmin && <Segmented ariaLabel="Seção" value={tab} onChange={setTab} options={[{ value: 'conversas', label: 'Conversas' }, { value: 'simulador', label: 'Simulador' }, { value: 'configuracao', label: 'Configuração' }]} />}
        </div>
      </div>
      {starting && <NewConversationDialog storeId={storeId} onClose={() => setStarting(false)} onDone={(id) => { setTab('conversas'); setParams({ conversa: id }); }} />}
      {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading || !data ? <Spinner /> : tab === 'simulador' ? (
        <Simulator storeId={storeId} conversations={all} />
      ) : tab === 'configuracao' ? (
        <ConnectionTab storeId={storeId} settings={data.settings} />
      ) : (
        <div className={cn('flex min-h-[420px] overflow-hidden rounded-xl border border-line bg-white shadow-card', isAdmin ? 'h-[calc(100dvh-13rem)] lg:h-[calc(100dvh-9.5rem)]' : 'h-[calc(100dvh-16rem)] lg:h-[calc(100dvh-10.5rem)]')}>
          <div className={cn('min-h-0 w-full flex-col border-r border-black/10 lg:flex lg:w-[360px] lg:shrink-0', openId ? 'hidden' : 'flex')}>
            <ChatList storeId={storeId} rows={all} openId={openId} onOpen={(id) => setParams({ conversa: id })} onNew={() => setStarting(true)} />
          </div>
          {openId ? (
            // no celular o chat toma a tela inteira, como no aplicativo
            <div className="fixed inset-0 z-40 flex bg-white lg:relative lg:inset-auto lg:z-auto lg:min-w-0 lg:flex-1">
              <ConversationView key={openId} storeId={storeId} id={openId} title={open ? chatTitle(open) : 'Conversa'} onBack={() => setParams({})} />
            </div>
          ) : (
            <div className="hidden flex-1 flex-col items-center justify-center gap-3 bg-[#f0f2f5] text-center text-[#667781] lg:flex">
              <MessageCircle className="h-14 w-14 text-[#aebac1]" aria-hidden />
              <p className="text-lg text-[#41525d]">Selecione uma conversa</p>
              <p className="max-w-xs text-[13px]">Envie textos, PDFs, imagens e mensagens de voz direto daqui.</p>
            </div>
          )}
        </div>
      )}
    </>
  );
}
