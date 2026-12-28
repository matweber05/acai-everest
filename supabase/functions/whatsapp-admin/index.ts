import { readEnv } from '../_shared/runtime.ts';
import { handleAdmin } from '../_shared/admin.ts';

const env = readEnv((k) => Deno.env.get(k));
Deno.serve((req) => handleAdmin(req, env));
