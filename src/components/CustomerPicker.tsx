import { useMemo, useState } from 'react';
import { Plus, X } from 'lucide-react';
import { useStore } from '@/contexts/AuthContext';
import { useCustomers } from '@/lib/api';
import { formatDocument } from '@/lib/format';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/form';
import { CustomerFormDialog } from '@/features/customers/CustomerFormDialog';

/** Escolhe um cliente ativo digitando o código de 4 dígitos, o nome ou o CPF/CNPJ. */
export function CustomerPicker({ value, onChange, invalid }: { value: string; onChange: (id: string) => void; invalid?: boolean }) {
  const { storeId } = useStore();
  const { data = [] } = useCustomers(storeId);
  const [q, setQ] = useState('');
  const [creating, setCreating] = useState(false);
  const selected = data.find((c) => c.id === value);

  const results = useMemo(() => {
    const t = q.trim().toLowerCase().replace(/^#/, '');
    if (!t) return [];
    const td = t.replace(/\D/g, '');
    return data.filter((c) => c.active && (c.code === t || c.code.startsWith(t) && /^\d+$/.test(t)
      || `${c.name} ${c.trade_name ?? ''}`.toLowerCase().includes(t) || (td.length >= 3 && (c.document ?? '').includes(td)))).slice(0, 6);
  }, [data, q]);

  if (selected) {
    return (
      <div className="flex items-center justify-between gap-2 rounded-xl border border-line bg-acai-50/50 px-3 py-2">
        <div className="min-w-0 text-sm">
          <span className="mr-2 rounded-lg bg-acai-100 px-2 py-0.5 font-mono text-[12.5px] font-bold tracking-wider text-acai-900">{selected.code}</span>
          <span className="font-medium">{selected.trade_name || selected.name}</span>
          {selected.document && <span className="ml-2 text-[12px] text-ink-muted">{formatDocument(selected.document)}</span>}
        </div>
        <button type="button" className="rounded p-1 text-ink-soft hover:text-red-600" aria-label="Trocar cliente" onClick={() => { onChange(''); setQ(''); }}><X className="h-4 w-4" /></button>
      </div>
    );
  }
  return (
    <div className="space-y-1.5">
      <div className="flex gap-2">
        <Input aria-label="Cliente" aria-invalid={invalid} placeholder="Código, nome ou CPF/CNPJ do cliente" value={q} onChange={(e) => setQ(e.target.value)}
          className={invalid ? 'border-red-400' : undefined}
          onKeyDown={(e) => { if (e.key === 'Enter' && results[0]) { e.preventDefault(); onChange(results[0].id); setQ(''); } }} />
        <Button type="button" variant="secondary" onClick={() => setCreating(true)} aria-label="Novo cliente"><Plus className="h-4 w-4" /></Button>
      </div>
      {q.trim() && (
        results.length === 0 ? <p className="px-1 text-[12.5px] text-ink-muted">Nenhum cliente ativo encontrado.</p> : (
          <ul className="overflow-hidden rounded-xl border border-line bg-white">
            {results.map((c) => (
              <li key={c.id}>
                <button type="button" className="flex w-full items-center gap-2 px-3 py-2 text-left text-sm hover:bg-acai-50" onClick={() => { onChange(c.id); setQ(''); }}>
                  <span className="rounded-lg bg-acai-100 px-2 py-0.5 font-mono text-[12.5px] font-bold tracking-wider text-acai-900">{c.code}</span>
                  <span className="truncate font-medium">{c.trade_name || c.name}</span>
                </button>
              </li>
            ))}
          </ul>
        )
      )}
      <CustomerFormDialog open={creating} onOpenChange={setCreating} customer={null} onSaved={(c) => { onChange(c.id); setQ(''); }} />
    </div>
  );
}
