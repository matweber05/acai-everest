#!/usr/bin/env bash
# Pagamentos simultâneos ao mesmo representante. Roda depois de 17_commission_admin.sql.
set -uo pipefail
DB=${1:-acai_test}
Q="psql -q -X -t -A -v ON_ERROR_STOP=1 -d $DB"
LOGIN="select tst.login('mae@acai.test'); set role authenticated;"
TMP=$(mktemp -d)
$Q -c "$LOGIN select tst.put('p4', public.create_sale(tst.get('loja')::uuid, tst.com_sale('cp', 100, null))->>'sale_id'); " >/dev/null || exit 1
$Q -c "$LOGIN select public.admin_approve_commissions(tst.get('loja')::uuid, tst.ids('p4'));" >/dev/null || exit 1
for i in $(seq 1 6); do ( $Q -c "$LOGIN select tst.pay(15);" >"$TMP/r$i" 2>&1; echo $? >"$TMP/r$i.rc" ) & done
wait
OK=$(grep -l '^0$' "$TMP"/r*.rc | wc -l | tr -d ' ')
LEFT=$($Q -c "select tst.bal()")
# 42,00 aprovados: cabem dois pagamentos de 15
if [[ "$OK" == "2" && "$LEFT" == "0.00|12.00|135.00" ]]; then echo "  ok - 6 pagamentos simultâneos: não passa do saldo"
else echo "FALHOU: pagamentos (ok=$OK saldo=$LEFT)"; cat "$TMP"/r1; exit 1; fi
rm -rf "$TMP"
