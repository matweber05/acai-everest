import { lazy, Suspense } from 'react';
import { NavLink, Navigate, useLocation } from 'react-router-dom';
import { ClipboardList, Inbox, LayoutDashboard, TrendingUp, Lightbulb, Repeat, MessageCircle, UserRound, Users } from 'lucide-react';
import { Brand, Greeting, UserBox } from '@/components/layout/AppLayout';
import { NotificationBell } from '@/components/NotificationBell';
import { PageHeader, Spinner } from '@/components/ui/misc';
import { ProfileTab } from '@/features/settings/ProfileTab';
import { useStore } from '@/contexts/AuthContext';
import { WaNotifier } from '@/features/whatsapp/WaNotifier';
import { RepFollowUp } from './RepFollowUp';
import { RepDashboard, RepPerformance } from './RepDashboard';
import { RepLeadsPage } from './RepLeadsPage';
import { RepOrdersPage } from './RepOrdersPage';
import { RepWalletPage } from './RepWalletPage';
import { cn } from '@/lib/utils';

const WhatsAppPage = lazy(() => import('@/features/whatsapp/WhatsAppPage'));
const IntelligencePage = lazy(() => import('@/features/intelligence/IntelligencePage'));

const NAV = [
  { to: '/', label: 'Dashboard', short: 'Início', icon: LayoutDashboard },
  { to: '/leads', label: 'Meus Leads', short: 'Leads', icon: Inbox },
  { to: '/carteira', label: 'Minha Carteira', short: 'Carteira', icon: Users },
  { to: '/inteligencia', label: 'Inteligência Comercial', short: 'Alertas', icon: Lightbulb },
  { to: '/whatsapp', label: 'WhatsApp', short: 'Chat', icon: MessageCircle },
  { to: '/follow-up', label: 'Follow-ups', short: 'Follow', icon: Repeat },
  { to: '/pedidos', label: 'Meus Pedidos', short: 'Pedidos', icon: ClipboardList },
  { to: '/desempenho', label: 'Meu Desempenho', short: 'Números', icon: TrendingUp },
  { to: '/perfil', label: 'Perfil', short: 'Perfil', icon: UserRound },
];

/** Área do representante. */
export function RepLayout() {
  const { pathname } = useLocation();
  const { storeId } = useStore();
  if (!NAV.some((n) => n.to === pathname)) return <Navigate to="/" replace />;

  return (
    <div className="min-h-dvh lg:pl-64">
      <WaNotifier />
      <aside className="fixed inset-y-0 left-0 z-30 hidden w-64 flex-col bg-acai-900 px-3 py-4 lg:flex">
        <div className="px-2 pb-5"><Brand subtitle="Área comercial" /></div>
        <nav className="flex-1 space-y-0.5 overflow-y-auto" aria-label="Menu principal">
          {NAV.map((n) => (
            <NavLink key={n.to} to={n.to} end
              className={({ isActive }) => cn(
                'flex items-center gap-3 rounded-xl px-3 py-2.5 text-[14px] font-medium transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-mango-400',
                isActive ? 'bg-white/10 text-white shadow-[inset_3px_0_0_theme(colors.mango.400)]' : 'text-acai-100/80 hover:bg-white/5 hover:text-white',
              )}>
              <n.icon className="h-[18px] w-[18px] shrink-0" aria-hidden />{n.label}
            </NavLink>
          ))}
        </nav>
        <UserBox />
      </aside>

      <header className="sticky top-0 z-30 bg-acai-900 px-4 pb-2.5 pt-[calc(0.625rem+env(safe-area-inset-top))] lg:hidden">
        <div className="flex items-center justify-between gap-2">
          <Brand compact subtitle="Área comercial" />
          <NotificationBell className="text-white hover:bg-white/10" />
        </div>
      </header>

      <main className={cn('mx-auto px-4 pb-28 pt-5 sm:px-6 lg:px-8 lg:pb-12 lg:pt-6', pathname === '/leads' ? 'max-w-[112rem]' : 'max-w-7xl')}>
        <div className="mb-3 hidden items-center justify-between lg:flex">
          <Greeting />
          <NotificationBell className="text-ink-soft hover:bg-white" />
        </div>
        {pathname === '/whatsapp' ? <Suspense fallback={<Spinner />}><WhatsAppPage key={storeId} /></Suspense>
          : pathname === '/inteligencia' ? <Suspense fallback={<Spinner />}><IntelligencePage key={storeId} /></Suspense>
          : pathname === '/pedidos' ? <RepOrdersPage key={storeId} storeId={storeId} />
          : pathname === '/follow-up' ? <RepFollowUp key={storeId} storeId={storeId} />
          : pathname === '/leads' ? <RepLeadsPage key={storeId} storeId={storeId} />
          : pathname === '/carteira' ? <RepWalletPage key={storeId} storeId={storeId} />
          : pathname === '/desempenho' ? <RepPerformance key={storeId} storeId={storeId} />
          : pathname === '/perfil' ? (
            <>
              <PageHeader title="Perfil" />
              <ProfileTab />
              {/* no celular o menu lateral não aparece: trocar de loja e sair ficam aqui */}
              <div className="mt-5 rounded-2xl bg-acai-900 p-3 lg:hidden"><UserBox /></div>
            </>
          ) : <RepDashboard key={storeId} storeId={storeId} />}
      </main>

      <nav className="fixed inset-x-0 bottom-0 z-30 grid grid-cols-9 border-t border-line bg-white/95 pb-[env(safe-area-inset-bottom)] backdrop-blur lg:hidden" aria-label="Navegação rápida">
        {NAV.map((n) => (
          <NavLink key={n.to} to={n.to} end
            className={({ isActive }) => cn('flex flex-col items-center gap-0.5 py-2 text-[10px] font-medium', isActive ? 'text-acai-700' : 'text-ink-soft')}>
            <n.icon className="h-[22px] w-[22px]" />{n.short}
          </NavLink>
        ))}
      </nav>
    </div>
  );
}
