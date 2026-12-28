import { readEnv } from '../_shared/runtime.ts';
import { handleWebhook } from '../_shared/webhook.ts';

declare const EdgeRuntime: { waitUntil(p: Promise<unknown>): void } | undefined;
const env = readEnv((k) => Deno.env.get(k));

Deno.serve((req) => handleWebhook(req, env, (p) => {
  if (typeof EdgeRuntime !== 'undefined') EdgeRuntime.waitUntil(p);
}));
