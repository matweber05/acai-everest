-- Resumo diário (migration 046). Roda depois de 22 (usa a loja e mae@acai.test).
\set ON_ERROR_STOP 1
set client_min_messages = warning;

select tst.login('mae@acai.test');
set role authenticated;
select tst.ok(not (public.admin_report_settings(tst.get('loja')::uuid)->>'enabled')::boolean, 'nasce desligado');
select tst.throws($$select public.admin_save_report_settings(tst.get('loja')::uuid, true, '[]')$$, 'ao menos um', 'não liga sem destinatário');
select tst.throws($$select public.admin_save_report_settings(tst.get('loja')::uuid, true, '[{"phone":"123"}]')$$, 'Telefone inválido', 'telefone curto');
select public.admin_save_report_settings(tst.get('loja')::uuid, true, '[{"name":"Ana","phone":"(11) 98888-7777"},{"name":"Repetida","phone":"5511988887777"}]');
select tst.ok(public.admin_report_settings(tst.get('loja')::uuid)->'recipients' = '[{"name":"Ana","phone":"5511988887777"}]'::jsonb, 'normaliza e não repete');
select tst.throws($$select public.report_data(tst.get('loja')::uuid)$$, 'permission denied', 'leitura do envio é só do servidor');
reset role;

select tst.ok(jsonb_array_length(public.report_pending()) = 1, 'loja ligada aparece');
select tst.ok(public.report_data(tst.get('loja')::uuid) ?& array['today', 'rules', 'recipients', 'sales'], 'dados do resumo');
select tst.ok(public.report_claim(tst.get('loja')::uuid, current_date, '5511988887777'), 'primeira vez envia');
select tst.ok(not public.report_claim(tst.get('loja')::uuid, current_date, '5511988887777'), 'não duplica');
select public.report_mark(tst.get('loja')::uuid, current_date, '5511988887777', 'retry', 'HTTP 500');
select tst.ok(public.report_claim(tst.get('loja')::uuid, current_date, '5511988887777'), 'falha temporária pode repetir');
select public.report_mark(tst.get('loja')::uuid, current_date, '5511988887777', 'sent', null);
select tst.ok(not public.report_claim(tst.get('loja')::uuid, current_date, '5511988887777'), 'enviado não repete');
