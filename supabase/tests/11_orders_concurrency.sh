#!/usr/bin/env bash
# 5 aprovações e depois 5 conversões simultâneas do MESMO pedido. Roda depois de 10_orders.sql.
set -uo pipefail
DB=${1:-acai_test}
Q="psql -q -X -t -A -v ON_ERROR_STOP=1 -d $DB"
LOGIN="select tst.login('mae@acai.test'); set role authenticated;"
TMP=$(mktemp -d)

race() { # nome, sql
  for i in $(seq 1 5); do ( $Q -c "$LOGIN $2" >"$TMP/$1$i" 2>&1; echo $? >"$TMP/$1$i.rc" ) & done
  wait
  grep -l '^0$' "$TMP/$1"*.rc | wc -l | tr -d ' '
}

BEFORE=$($Q -c "select quantity from public.stock_balances where product_id = tst.get('prod_o')::uuid")
OK=$(race apr "select public.admin_review_order(tst.get('loja')::uuid, tst.get('o2')::uuid, 'approve', null, true);")
N=$($Q -c "select count(*) from public.order_approvals where order_id = tst.get('o2')::uuid and action = 'approved'")
if [[ "$OK" == "1" && "$N" == "1" ]]; then echo "  ok - 5 aprovações simultâneas: só 1 registrada"
else echo "FALHOU: aprovação (ok=$OK registros=$N)"; cat "$TMP"/apr1; exit 1; fi

OK=$(race conv "select public.staff_convert_order(tst.get('loja')::uuid, tst.get('o2')::uuid, 'pix');")
SALES=$($Q -c "select count(*) from public.sales where notes = 'Pedido #' || (select number from public.orders where id = tst.get('o2')::uuid)")
AFTER=$($Q -c "select quantity from public.stock_balances where product_id = tst.get('prod_o')::uuid")
if [[ "$OK" == "5" && "$SALES" == "1" && "$($Q -c "select $BEFORE - $AFTER = 2")" == "t" ]]; then
  echo "  ok - 5 conversões simultâneas: 1 venda, estoque baixado uma vez"
else echo "FALHOU: conversão (ok=$OK vendas=$SALES antes=$BEFORE depois=$AFTER)"; cat "$TMP"/conv1; exit 1; fi
rm -rf "$TMP"
