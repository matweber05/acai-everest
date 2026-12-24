#!/usr/bin/env bash
# Recebimentos e primeiras vendas simultâneas. Roda depois de 14_commissions.sql.
set -uo pipefail
DB=${1:-acai_test}
Q="psql -q -X -t -A -v ON_ERROR_STOP=1 -d $DB"
LOGIN="select tst.login('mae@acai.test'); set role authenticated;"
TMP=$(mktemp -d)

race() { # n, sql
  for i in $(seq 1 $1); do ( $Q -c "$LOGIN $2" >"$TMP/r$i" 2>&1; echo $? >"$TMP/r$i.rc" ) & done
  wait
  grep -l '^0$' "$TMP"/r*.rc | wc -l | tr -d ' '
}

SALE="select public.create_sale(tst.get('loja')::uuid, tst.com_sale('cconc', 100))->>'sale_id'"
OK=$(race 5 "$SALE;")
FIRST=$($Q -c "select count(*) filter (where commission_type = 'FIRST_PURCHASE') || '/' || count(*) from public.sale_commission_terms where customer_id = tst.get('cconc')::uuid")
if [[ "$OK" == "5" && "$FIRST" == "1/5" ]]; then echo "  ok - 5 primeiras vendas simultâneas: só 1 é primeira compra"
else echo "FALHOU: primeiras vendas (ok=$OK $FIRST)"; cat "$TMP"/r1; exit 1; fi

ID=$($Q -c "select sale_id from public.sale_commission_terms where customer_id = tst.get('cconc')::uuid and commission_type = 'FIRST_PURCHASE'")
rm -f "$TMP"/r*
OK=$(race 8 "select public.register_sale_receipt(tst.get('loja')::uuid, '$ID', 300);")
SUM=$($Q -c "select sum(received_amount) || '/' || sum(commission_amount) || '/' || count(*) from public.commissions where sale_id = '$ID'")
if [[ "$OK" == "5" && "$SUM" == "1500.00/78.75/5" ]]; then echo "  ok - 8 recebimentos simultâneos: não passa do saldo, comissão exata"
else echo "FALHOU: recebimentos (ok=$OK $SUM)"; cat "$TMP"/r1; exit 1; fi
rm -rf "$TMP"
