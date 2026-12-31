import type { ProductSale } from '@/types/db';

export interface ComparedProduct { product_id: string; name: string; unit: string; a: number; b: number }

/** Junta as vendas por produto de dois dias; quem vendeu só em um deles fica com 0 no outro. */
export function compareSales(a: ProductSale[], b: ProductSale[], metric: 'quantity' | 'revenue'): ComparedProduct[] {
  const rows = new Map<string, ComparedProduct>();
  const add = (list: ProductSale[], side: 'a' | 'b') => {
    for (const p of list) {
      const row = rows.get(p.product_id) ?? { product_id: p.product_id, name: p.name, unit: p.unit, a: 0, b: 0 };
      row[side] += Number(p[metric]);
      rows.set(p.product_id, row);
    }
  };
  add(a, 'a');
  add(b, 'b');
  return [...rows.values()].sort((x, y) => y.a + y.b - (x.a + x.b));
}

/** Variação percentual de `a` para `b`; null quando não há base de comparação. */
export const variation = (a: number, b: number) => (a ? ((b - a) / a) * 100 : null);
