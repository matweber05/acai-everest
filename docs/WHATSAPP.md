# Pré-qualificação pelo WhatsApp (SAVIA)

## Situação

| Item | Estado |
|---|---|
| Questionário, lead no CRM, simulador, atendimento humano, telas | Implementado e testado localmente |
| Webhook e envio pela Cloud API | Implementado e testado contra uma Meta **simulada** |
| Migration 036 e frontend | Publicados em 28/12/2026 |
| Chat no estilo WhatsApp Web e anexos (migration 037) | Publicados em 28/12/2026; envio de anexos ainda não testado com a Meta real |
| Edge Functions | Publicadas em 28/12/2026, com os segredos cadastrados |
| Conta da Meta (WABA, número, token, webhook) | Número conectado e app inscrito na WABA em 28/12/2026; envio e recebimento reais ainda não conferidos |
| Respostas a mensagens reais | Desligadas por padrão |

## Anexos

- Enviar: PDF, documentos do Office, texto, JPG/PNG (até 5 MB), áudio (até 16 MB) e mensagem de voz gravada no navegador (OGG/Opus). Só com o atendimento assumido e a janela de 24 h aberta.
- Receber: o webhook baixa o arquivo (até 16 MB) para o bucket privado `whatsapp-media`. Se o download falhar, a mensagem mostra **Baixar**; a Meta guarda o arquivo por 7 dias.
- Acesso aos arquivos: só administradores da loja, por link temporário.
- **Apagar testes** não remove os arquivos enviados em conversas de teste.
- Publicar, nesta ordem: migration 037, as duas Edge Functions, frontend.

## Como funciona

```
WhatsApp ─► Meta ─► whatsapp-webhook ─► wa_ingest (uma transação) ─► conversa, mensagens, b2b_leads
                          └─► envia a fila pela Graph API
CRM ─► admin_wa_* (RPC, só admin)        CRM ─► whatsapp-admin ─► verificar conexão / enviar resposta
```

- O motor está no banco (`supabase/migrations/20261013000036_whatsapp.sql`); o adaptador da Meta, em `supabase/functions/`.
- O simulador usa o mesmo motor: nada é enviado e o lead fica marcado como **Teste** (fora dos indicadores, sem atribuição nem conversão).
- Idempotência pelo id da mensagem; travas por contato e por telefone impedem conversa ou lead duplicado.

### Roteiro e regras

A assistente virtual se chama Lila e chama a pessoa pelo primeiro nome.

Apresentação e nome → aviso e aceite → tipo de estabelecimento → cidade/UF → produtos → faixa mensal → frequência → estabelecimento. O lead só é criado depois do aceite (ou quando há atendimento humano).

| Situação | O que acontece |
|---|---|
| "não sei", "pular" | Pula a pergunta |
| "atendente", "humano", "falar com alguém" ou irritação | Atendimento humano; o bot se cala |
| "parar" | Confirma uma vez e não envia mais nada, até "começar" ou "voltar" |
| Resposta não entendida | 1ª repete, 2ª oferece atendente, 3ª transfere |
| Sem resposta pelo prazo configurado (24 h) | Incompleto; ao voltar, continua de onde parou. Após 7 dias, recomeça |
| Contato sem telefone (nome de usuário do WhatsApp) | O bot pergunta o telefone |
| Telefone que já é lead | Completa só campos vazios; nunca sobrescreve |
| Telefone que já é cliente | Não cria lead; avisa o administrador |
| Número de fora do Brasil | Fica só na tela do WhatsApp (o CRM aceita telefone brasileiro) |

**Qualificado:** estabelecimento, cidade, produtos e faixa ou frequência. Volume baixo ou cidade fora da área nunca descartam o lead.

O lead é criado quando o contato aceita o aviso (ou pede uma pessoa) e é completado a cada resposta.

## Quem atende

O administrador vê todas as conversas. O representante vê e responde **só as da própria carteira** (cliente: dono do cadastro; lead: responsável), inclusive anexos, e pode chamar esses contatos com um modelo aprovado. Transferiu o contato, o acesso vai junto. Sem responsável, fica com o administrador. A regra está no banco (migration 044).

## Leads do site

Quem envia o formulário da landing page recebe na hora o modelo `lead_site_boas_vindas` (primeiro nome e estabelecimento). Na primeira resposta, a Lila guarda o interesse, envia o catálogo em PDF, avisa os administradores e passa a conversa para a equipe. Sem resposta, o contato pode entrar no follow-up **Lead sem resposta**.

Liga em **WhatsApp → Conexão → Leads do site**, onde o catálogo também é trocado. Exige o modelo aprovado. Em produção, rodar `supabase/lp_kick.sql` para o envio imediato.

## Conversas iniciadas pela equipe

**WhatsApp → Nova conversa**, ou o botão **Conversa no CRM** no lead e no cliente (só administradores).

- O telefone é procurado em Leads e Clientes; o cadastro existente é reaproveitado. Sem cadastro, cria um lead (origem do cadastro do administrador, fonte `manual`), com vendedor opcional.
- Para iniciar o contato só vale **modelo aprovado**, confirmando que o contato autorizou (fica registrado quem e quando). A Meta pode cobrar pelo envio. "Salvar sem enviar" funciona mesmo sem a Meta.
- Texto livre só dentro da janela de 24 h desde a última mensagem do contato. O bloqueio é feito no banco.
- Quem inicia assume a conversa; o bot não responde até alguém devolver.
- Cada mensagem fica ligada à conversa (lead e/ou cliente) e ao **vendedor responsável** no momento (representante do lead ou do cliente).
- A lista de modelos é atualizada ao abrir a janela. Não são enviados: cabeçalho com imagem/vídeo/documento, botão com link variável e autenticação.

## Ativação em produção

Cada passo que mexe em produção precisa de autorização.

### 1. Banco
A migration 036 já está em produção (28/12/2026). Para desfazer: `supabase/rollback/20261013000036_rollback.sql` (apaga conversas e leads criados pelo WhatsApp).

Migrations futuras: o histórico remoto está vazio, então **não use `supabase db push`**. Faça backup, ensaie numa cópia e aplique o arquivo com `supabase db query --linked -f`, numa transação.

### 2. Meta
- [ ] Negócio verificado no Gerenciador de Negócios.
- [ ] App do tipo Business com o produto WhatsApp, ligado a uma **WABA**.
- [ ] Número **registrado na Cloud API**. Ele deixa de funcionar no aplicativo WhatsApp comum (salvo no modo de coexistência).
- [ ] Token permanente de usuário do sistema com `whatsapp_business_messaging` e `whatsapp_business_management`.
- [ ] Anotados: App Secret, Phone Number ID e WABA ID.
- [ ] Forma de pagamento e nome de exibição aprovados.
- [ ] Pelo menos um **modelo aprovado** no Gerenciador do WhatsApp, para iniciar conversas.
- [ ] Conferidas as regras atuais de identificadores de usuário (BSUID), que mudaram em 2026.

### 3. Funções e segredos
```bash
cp supabase/functions/.env.example supabase/functions/.env   # preencher; o arquivo é ignorado pelo git
supabase secrets set --env-file supabase/functions/.env
supabase functions deploy whatsapp-webhook
supabase functions deploy whatsapp-admin
```

### 4. Webhook
No app da Meta, em WhatsApp → Configuração:
- URL: `https://<projeto>.supabase.co/functions/v1/whatsapp-webhook` (aparece na tela WhatsApp → Configuração)
- Token de verificação: o mesmo de `META_VERIFY_TOKEN`
- Assinar o campo `messages` e inscrever o app na WABA.

### 5. Homologação
- [ ] No CRM: WhatsApp → Configuração → **Verificar conexão**: todos os itens verdes.
- [ ] Informar o link da política de privacidade (texto revisado pelo jurídico, incluindo a base legal).
- [ ] Testar no **Simulador** e apagar os testes.
- [ ] Ligar **Responder mensagens reais** e testar com um telefone da equipe: fluxo completo, "atendente", resposta pelo CRM, "parar".
- [ ] Testar um anúncio Click-to-WhatsApp e conferir a origem "Anúncio da Meta".
- [ ] Só então divulgar o número.

Para interromper: desligue "Responder mensagens reais". As mensagens continuam registradas.

## Testes

- `npm run test:db`: fluxo completo, inválidas, abandono, duplicidade, concorrência, opt-out, handoff, isolamento (`20_whatsapp.sql`, `21_whatsapp_concurrency.sh`).
- `npm test`: assinatura, verificação do webhook, leitura do evento e formato de envio (`src/lib/whatsapp.test.ts`).

## Limites desta versão

- Modelos com mídia, link variável ou de autenticação não são enviados por aqui.
- Os representantes não têm caixa de entrada: só administradores iniciam e respondem.
- Não lê áudio, imagem ou documento.
- A tela de atendimento é só para administradores; não é uma caixa de entrada completa.
- Envio que a Meta não confirmar (queda de rede) fica como falha e não é repetido sozinho.
- O aceite registra a concordância com o atendimento comercial, **não** consentimento de marketing.
- Não há rotina de exclusão ou retenção de conversas; defina o prazo com o jurídico.
