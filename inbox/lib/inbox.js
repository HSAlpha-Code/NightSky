import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { matches } from './password.js';

const cookieName = '__Host-nightsky';
const lifetime = 8 * 3600;
const day = 86400000;
const sessionPath = 'auth/owner.json';
const reportId = /^\d{13}-[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/;
const hash = value => createHash('sha256').update(value).digest('hex');
const cookie = token => ({
  'Set-Cookie': cookieName + '=' + token + '; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=' +
    (token ? lifetime : 0),
});
const reply = (status, data = {}, headers = {}) => Response.json(data, {
  status, headers: { 'Cache-Control': 'private, no-store', ...headers },
});

async function parse(request) {
  if (request.headers.get('content-type')?.split(';')[0].trim().toLowerCase() !== 'application/json')
    throw reply(415);
  const max = 25000; // Includes escaped Unicode for up to 4000 UTF-16 units.
  if (Number(request.headers.get('content-length')) > max) throw reply(413);
  const bytes = new Uint8Array(max);
  let size = 0;
  for await (const chunk of request.body ?? []) {
    if (size + chunk.length > max) throw reply(413);
    bytes.set(chunk, size);
    size += chunk.length;
  }
  try {
    const input = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes.subarray(0, size)));
    if (input && typeof input === 'object' && !Array.isArray(input)) return input;
  } catch { /* Return a generic error without echoing submissions. */ }
  throw reply(400);
}

function newReport(input, now) {
  const { kind, message, rating } = input;
  if (Object.keys(input).some(key => !['kind', 'message', 'rating'].includes(key)) ||
      !['feedback', 'bug'].includes(kind) || typeof message !== 'string' ||
      !message.trim() || message.length > 4000 ||
      (rating !== undefined && (kind !== 'feedback' || !Number.isInteger(rating) || rating < 1 || rating > 5)))
    throw reply(422);
  // Reverse timestamps keep newest reports first in lexicographic storage listings.
  const id = String(9999999999999 - now).padStart(13, '0') + '-' + randomUUID();
  return { id, kind, message: message.trim(), rating, created: now, resolved: false };
}

async function authenticate(request, db, secret, now) {
  const token = request.headers.get('cookie')?.split(/;\s*/)
    .find(part => part.startsWith(cookieName + '='))?.slice(cookieName.length + 1);
  if (!token || !/^[\w-]{43}$/.test(token)) throw reply(401);
  const session = await db.read(sessionPath);
  if (!session || !(session.data.expires > now) || session.data.hash !== hash(secret + token))
    throw reply(401);
  return session;
}

async function handle(route, request, db, secret, now) {
  if (!/^[a-f0-9]{32}\.[a-f0-9]{128}$/.test(secret)) return reply(503);
  const { method } = request;
  const url = new URL(request.url);
  const origin = request.headers.get('origin');
  const submission = route === 'reports' && method === 'POST';
  // Native clients omit Origin. All owner mutations require an exact same-origin request.
  if ((origin || (!submission && method !== 'GET')) && origin !== url.origin) return reply(403);
  if (submission) {
    const report = newReport(await parse(request), now);
    await db.write('reports/' + report.id + '.json', report, { ttlDays: 60 });
    return reply(201, { received: true });
  }
  if (route === 'session' && method === 'POST') {
    const { username, password } = await parse(request);
    if (!(await matches(password, secret)) || username !== 'hsalpha-code') return reply(401);
    const token = randomBytes(32).toString('base64url');
    await db.write(sessionPath, { hash: hash(secret + token), expires: now + lifetime * 1000 },
      { allowOverwrite: true, ttlDays: 1 });
    return reply(200, {}, cookie(token));
  }
  const session = await authenticate(request, db, secret, now);
  if (route === 'session') {
    if (method !== 'DELETE') return reply(405);
    await db.remove(sessionPath, session.etag);
    return reply(200, {}, cookie(''));
  }
  if (method === 'GET') {
    const cursor = url.searchParams.get('cursor') || undefined;
    if (cursor && cursor.length > 2048) return reply(400);
    return reply(200, { ...await db.page(cursor), expires: session.data.expires });
  }
  if (!['PATCH', 'DELETE'].includes(method)) return reply(405);
  const { id, resolved } = await parse(request);
  if (typeof id !== 'string' || !reportId.test(id) ||
      (method === 'PATCH' && typeof resolved !== 'boolean')) return reply(422);
  const path = 'reports/' + id + '.json';
  const report = await db.read(path);
  if (!report) return reply(404);
  if (method === 'DELETE') {
    await db.remove(path, report.etag);
    return reply(200);
  }
  const remaining = Math.ceil((report.data.created + 60 * day - now) / day);
  if (remaining <= 0) return reply(404);
  await db.write(path, { ...report.data, resolved }, { ifMatch: report.etag, ttlDays: remaining });
  return reply(200);
}

export function endpoint(route, db, env = process.env, clock = Date.now) {
  return async request => {
    try {
      return await handle(route, request, db, env.ADMIN_VERIFIER?.trim(), clock());
    } catch (error) {
      if (error instanceof Response) return error;
      // Keep report content, passwords and provider diagnostics out of logs and responses.
      console.error('Inbox operation failed', route, request.method, error.name);
      return reply(503);
    }
  };
}
