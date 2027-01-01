import { lazy, Suspense, type ReactNode } from 'react';
import { BrowserRouter, Navigate, Route, Routes, useLocation } from 'react-router-dom';
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { Toaster } from 'sonner';
import { AuthProvider, useAuth } from '@/contexts/AuthContext';
import { QuickActionsProvider } from '@/contexts/QuickActions';
import { isSupabaseConfigured } from '@/lib/supabase';
import { isNetworkError } from '@/lib/errors';
import { AppLayout } from '@/components/layout/AppLayout';
import { RepLayout } from '@/features/rep/RepLayout';
import { Spinner } from '@/components/ui/misc';
import { LoginPage } from '@/features/auth/LoginPage';
import { SignUpPage } from '@/features/auth/SignUpPage';
import { ForgotPasswordPage } from '@/features/auth/ForgotPasswordPage';
import { ResetPasswordPage } from '@/features/auth/ResetPasswordPage';
import { OnboardingPage } from '@/features/auth/OnboardingPage';
import { SetupMissingPage } from '@/features/auth/SetupMissingPage';

const DashboardPage = lazy(() => import('@/features/dashboard/DashboardPage'));
const StockPage = lazy(() => import('@/features/stock/StockPage'));
const InventoryListPage = lazy(() => import('@/features/inventory/InventoryListPage'));
const InventoryCountPage = lazy(() => import('@/features/inventory/InventoryCountPage'));
const ProductsPage = lazy(() => import('@/features/products/ProductsPage'));
const ProductDetailPage = lazy(() => import('@/features/products/ProductDetailPage'));
const MovementsPage = lazy(() => import('@/features/movements/MovementsPage'));
const SalesPage = lazy(() => import('@/features/sales/SalesPage'));
const NewSalePage = lazy(() => import('@/features/sales/NewSalePage'));
const SaleDetailPage = lazy(() => import('@/features/sales/SaleDetailPage'));
const PurchasesPage = lazy(() => import('@/features/purchases/PurchasesPage'));
const PurchaseFormPage = lazy(() => import('@/features/purchases/PurchaseFormPage'));
const PurchaseDetailPage = lazy(() => import('@/features/purchases/PurchaseDetailPage'));
const LeadsPage = lazy(() => import('@/features/leads/LeadsPage'));
const CommercialPage = lazy(() => import('@/features/commercial/CommercialPage'));
const OrdersPage = lazy(() => import('@/features/orders/OrdersPage'));
const RepresentativesPage = lazy(() => import('@/features/representatives/RepresentativesPage'));
const IntelligencePage = lazy(() => import('@/features/intelligence/IntelligencePage'));
const FollowUpPage = lazy(() => import('@/features/followup/FollowUpPage'));
const WhatsAppPage = lazy(() => import('@/features/whatsapp/WhatsAppPage'));
const CustomersPage = lazy(() => import('@/features/customers/CustomersPage'));
const CustomerDetailPage = lazy(() => import('@/features/customers/CustomerDetailPage'));
const SuppliersPage = lazy(() => import('@/features/suppliers/SuppliersPage'));
const ReportsPage = lazy(() => import('@/features/reports/ReportsPage'));
const FinancePage = lazy(() => import('@/features/finance/FinancePage'));
const SettingsPage = lazy(() => import('@/features/settings/SettingsPage'));

const queryClient = new QueryClient({
  defaultOptions: {
    queries: {
      staleTime: 30_000,
      refetchOnWindowFocus: true,
      // só tenta de novo quando o problema é de rede
      retry: (count, err) => isNetworkError(err) && count < 3,
    },
    mutations: { retry: false },
  },
});

function RequireAuth({ children }: { children: ReactNode }) {
  const { loading, session, store, recovering } = useAuth();
  const location = useLocation();
  if (loading) return <Spinner className="min-h-dvh" label="Abrindo o sistema…" />;
  if (!session) return <Navigate to="/entrar" replace state={{ from: location.pathname }} />;
  if (recovering) return <Navigate to="/redefinir-senha" replace />;
  if (!store) return <Navigate to="/bem-vindo" replace />;
  return <>{children}</>;
}

/**
 * O representante tem uma área separada: RepLayout não renderiza <Outlet />, então nenhuma tela
 * interna é montada para ele, qualquer que seja o endereço digitado. O banco também bloqueia.
 */
function Workspace() {
  const { role } = useAuth();
  if (role === 'representative') return <RepLayout />;
  return <QuickActionsProvider><AppLayout /></QuickActionsProvider>;
}

/** Rotas exclusivas de administrador (o banco também bloqueia). */
function AdminOnly({ children }: { children: ReactNode }) {
  const { isAdmin } = useAuth();
  if (!isAdmin) return <Navigate to="/" replace />;
  return <>{children}</>;
}

/** Endereço antigo das comissões, que agora ficam dentro de Representantes. */
function CommissionsRedirect() {
  const { search } = useLocation();
  return <Navigate to={`/representantes${search || '?aba=geral'}`} replace />;
}

export default function App() {
  if (!isSupabaseConfigured) return <SetupMissingPage />;
  return (
    <QueryClientProvider client={queryClient}>
      <AuthProvider>
        <BrowserRouter>
          <Suspense fallback={<Spinner className="min-h-[50vh]" />}>
            <Routes>
              <Route path="/entrar" element={<LoginPage />} />
              <Route path="/criar-conta" element={<SignUpPage />} />
              <Route path="/esqueci-senha" element={<ForgotPasswordPage />} />
              <Route path="/redefinir-senha" element={<ResetPasswordPage />} />
              <Route path="/bem-vindo" element={<OnboardingPage />} />
              <Route element={<RequireAuth><Workspace /></RequireAuth>}>
                <Route index element={<DashboardPage />} />
                <Route path="estoque" element={<StockPage />} />
                <Route path="estoque/inventario" element={<InventoryListPage />} />
                <Route path="estoque/inventario/:id" element={<InventoryCountPage />} />
                <Route path="produtos" element={<ProductsPage />} />
                <Route path="produtos/:id" element={<ProductDetailPage />} />
                <Route path="movimentacoes" element={<MovementsPage />} />
                <Route path="vendas" element={<SalesPage />} />
                <Route path="vendas/nova" element={<NewSalePage />} />
                <Route path="vendas/:id" element={<SaleDetailPage />} />
                <Route path="compras" element={<PurchasesPage />} />
                <Route path="compras/nova" element={<PurchaseFormPage />} />
                <Route path="compras/:id/editar" element={<PurchaseFormPage />} />
                <Route path="compras/:id" element={<PurchaseDetailPage />} />
                <Route path="leads" element={<LeadsPage />} />
                <Route path="whatsapp" element={<AdminOnly><WhatsAppPage /></AdminOnly>} />
                <Route path="follow-up" element={<AdminOnly><FollowUpPage /></AdminOnly>} />
                <Route path="inteligencia" element={<IntelligencePage />} />
                <Route path="pedidos" element={<OrdersPage />} />
                <Route path="comercial" element={<AdminOnly><CommercialPage /></AdminOnly>} />
                <Route path="comissoes" element={<CommissionsRedirect />} />
                <Route path="representantes" element={<AdminOnly><RepresentativesPage /></AdminOnly>} />
                <Route path="clientes" element={<CustomersPage />} />
                <Route path="clientes/:id" element={<CustomerDetailPage />} />
                <Route path="fornecedores" element={<SuppliersPage />} />
                <Route path="financeiro" element={<FinancePage />} />
                <Route path="despesas" element={<Navigate to="/financeiro?aba=despesas" replace />} />
                <Route path="relatorios" element={<ReportsPage />} />
                <Route path="configuracoes" element={<SettingsPage />} />
                <Route path="*" element={<Navigate to="/" replace />} />
              </Route>
            </Routes>
          </Suspense>
        </BrowserRouter>
        <Toaster position="top-center" richColors closeButton toastOptions={{ duration: 4500 }} />
      </AuthProvider>
    </QueryClientProvider>
  );
}

export { AdminOnly };
