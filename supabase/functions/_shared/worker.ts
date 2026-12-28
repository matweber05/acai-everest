import { safeEqual } from './meta.ts';
import { dispatch, rpc, type Env } from './runtime.ts';

/** Um passo do agendador de follow-up: o banco decide o que sai, aqui só se entrega à Meta. */
export async function handleWorker(req: Request, env: Env): Promise<Response> {
  if (req.method !== 'POST') return new Response('Method not allowed', { status: 405 });
  if (env.workerSecret.length < 24) return new Response('Agendador não configurado.', { status: 503 });
  if (!safeEqual(req.headers.get('x-worker-secret') ?? '', env.workerSecret)) return new Response('Unauthorized', { status: 401 });
  try {
    const conversations = await rpc<string[]>(env, 'fu_tick', {});
    let sent = 0, failed = 0;
    for (const id of conversations) {
      await dispatch(env, id).then((r) => { sent += r.sent; failed += r.failed; })
        .catch((e) => console.error('follow-up dispatch failed', id, e.code));
    }
    return new Response(JSON.stringify({ sent, failed }), { status: 200, headers: { 'content-type': 'application/json' } });
  } catch (e) {
    console.error('follow-up tick failed', (e as { code?: string }).code);
    return new Response('Retry', { status: 500 });
  }
}
