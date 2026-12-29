#!/usr/bin/env bash
# 10 entregas simultâneas da mesma mensagem e 10 mensagens "sim" simultâneas do mesmo contato:
# uma conversa, um lead, nenhuma etapa pulada.
set -eo pipefail
DB=$1
q() { psql -qtA -v ON_ERROR_STOP=1 -d "$DB" -c "$1"; }
call() { q "select public.wa_ingest(null, '5511960000001', '$1', 'text', '$2', null, null, null, now())" >/dev/null; }
q "update public.whatsapp_settings set enabled = true" >/dev/null
for _ in $(seq 10); do call wamid.same oi & done; wait
[ "$(q "select count(*) from public.whatsapp_messages where wa_message_id = 'wamid.same'")" = 1 ] || { echo "FALHOU: mensagem duplicada"; exit 1; }
call wamid.nome Ana
for i in $(seq 10); do call "wamid.sim$i" sim & done; wait
r=$(q "select (select count(*) from public.whatsapp_conversations where wa_id = '5511960000001') || ',' ||
              (select count(*) from public.b2b_leads where whatsapp = '11960000001')")
[ "$r" = "1,1" ] || { echo "FALHOU: conversa/lead = $r"; exit 1; }
# o primeiro "sim" aceita; os demais não são um tipo de estabelecimento e não podem preencher respostas
[ "$(q "select answers - 'name' = '{}'::jsonb from public.whatsapp_conversations where wa_id = '5511960000001'")" = t ] || { echo "FALHOU: etapa pulada"; exit 1; }
echo "  ok - concorrência do WhatsApp: 1 conversa, 1 lead"
