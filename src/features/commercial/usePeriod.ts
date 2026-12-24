import { useState } from 'react';
import { addDaysISO, todayISO } from '@/lib/format';

export type CommercialPreset = '30' | '90' | '365' | 'custom';

export function useCommercialPeriod() {
  const [preset, setPreset] = useState<CommercialPreset>('30');
  const [custom, setCustom] = useState(() => ({ from: addDaysISO(todayISO(), -29), to: todayISO() }));
  const range = preset === 'custom' ? custom : { from: addDaysISO(todayISO(), 1 - Number(preset)), to: todayISO() };
  return { preset, setPreset, custom, setCustom, from: range.from, to: range.to };
}
