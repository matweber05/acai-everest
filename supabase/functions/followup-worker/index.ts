import { readEnv } from '../_shared/runtime.ts';
import { handleWorker } from '../_shared/worker.ts';

const env = readEnv((k) => Deno.env.get(k));
Deno.serve((req) => handleWorker(req, env));
