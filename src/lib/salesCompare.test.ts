import { describe, expect, it } from 'vitest';
import { compareSales, variation } from './salesCompare';

const p = (product_id: string, quantity: number, revenue: number) => ({ product_id, name: product_id, unit: 'un', quantity, revenue });

describe('compareSales', () => {
  it('junta os dois dias, completa com zero e ordena pelo total', () => {
    const rows = compareSales([p('x', 2, 20), p('y', 1, 90)], [p('x', 5, 50), p('z', 3, 30)], 'quantity');
    expect(rows.map((r) => [r.product_id, r.a, r.b])).toEqual([['x', 2, 5], ['z', 0, 3], ['y', 1, 0]]);
    expect(compareSales([p('y', 1, 90)], [p('x', 5, 50)], 'revenue')[0].product_id).toBe('y');
  });
  it('calcula a variação e não divide por zero', () => {
    expect(variation(4, 5)).toBe(25);
    expect(variation(4, 0)).toBe(-100);
    expect(variation(0, 3)).toBeNull();
  });
});
