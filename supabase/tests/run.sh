#!/usr/bin/env bash
# Roda as migrations + testes num PostgreSQL local (não usa o Supabase real).
# Uso: PGHOST=/tmp/pg PGPORT=5433 PGUSER=postgres ./supabase/tests/run.sh
set -eo pipefail
cd "$(dirname "$0")/.."
DB=${TEST_DB:-acai_test}
psql -q -v ON_ERROR_STOP=1 -d postgres -c "drop database if exists $DB" -c "create database $DB"
for f in tests/00_supabase_shim.sql migrations/*.sql; do
  psql -q -v ON_ERROR_STOP=1 -d "$DB" -f "$f" >/dev/null 2>&1 || { echo "Falha ao aplicar $f"; psql -q -v ON_ERROR_STOP=1 -d "$DB" -f "$f"; exit 1; }
done
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/01_business_rules.sql 2>&1 | sed 's/^psql:[^ ]* WARNING:  /  /'
bash tests/02_concurrency.sh "$DB"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/05_leads.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"

psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/06_leads_admin.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/07_leads_conversion.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/08_representative_isolation.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/09_leads_wallet.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/10_orders.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
bash tests/11_orders_concurrency.sh "$DB"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/12_dashboards_notifications.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/13_receipts.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/14_commissions.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
bash tests/15_commissions_concurrency.sh "$DB"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/16_returns.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/17_commission_admin.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
bash tests/18_payments_concurrency.sh "$DB"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/19_commission_rep.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/20_whatsapp.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
bash tests/21_whatsapp_concurrency.sh "$DB"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/22_follow_up.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/23_admin_edita_lead.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/24_lead_do_site.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/25_rep_chat.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/26_admin_order.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/27_daily_report.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
psql -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB" -f tests/28_sales_intelligence.sql 2>&1 | sed "s/^psql:[^ ]* WARNING:  /  /"
