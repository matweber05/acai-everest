import { readEnv } from '../_shared/runtime.ts';
import { handleReport } from '../_shared/report.ts';

const env = readEnv((k) => Deno.env.get(k));
Deno.serve((req) => handleReport(req, env));
