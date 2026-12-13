import assert from 'node:assert/strict';
import test from 'node:test';
import { endpoint } from '../lib/inbox.js';
import { verifier } from '../lib/password.js';

const origin = 'https://example.test';
const owner = { username: 'hsalpha-code', password: 'local-test-only' };
const secret = await verifier(owner.password);
const bug = { kind: 'bug', message: '  Screen froze.  ' };
function fixture() {
  const data = new Map();
  const env = { ADMIN_VERIFIER: secret };
  let now = Date.now();
  const db = {
    async read(key) { return data.get(key); },
    async write(key, item, options) { data.set(key, { data: item, options, etag: 'v' }); },
    async remove(key, etag) { assert.equal(etag, 'v'); data.delete(key); },
    async page() {
      const reports = [...data.values()].map(entry => entry.data).filter(item => item.kind);
      return { reports, cursor: null };
    },
  };
  const request = (route, method, body, cookie = '', headers = {}) =>
    endpoint(route, db, env, () => now)(new Request(origin + '/api/' + route, {
      headers: { origin, cookie, 'content-type': 'application/json', ...headers },
      method, body: typeof body === 'string' ? body : JSON.stringify(body),
    }));
  const login = async () => {
    const response = await request('session', 'POST', owner);
    assert.equal(response.status, 200);
    const header = response.headers.get('set-cookie');
    assert.match(header, /^__Host-nightsky=.+; Path=\/; Secure; HttpOnly; SameSite=Strict; Max-Age=28800$/);
    return header.split(';')[0];
  };
  return { data, request, login, env, db, advance: ms => now += ms };
}

test('public submissions store only allowed data and never expose inbox contents', async () => {
  const { request, data } = fixture();
  for (const kind of ['bug', 'feedback']) {
    const response = await request('reports', 'POST', { kind, message: bug.message,
      rating: kind === 'feedback' ? 5 : undefined }, '', { origin: '' });
    assert.equal(response.status, 201);
    assert.deepEqual(await response.json(), { received: true });
  }
  assert.equal(data.size, 2);
  const [first, second] = [...data.values()];
  assert.equal(first.data.message, bug.message.trim());
  assert.equal(first.options.ttlDays, 60);
  assert.equal(second.data.rating, 5);
  for (const method of ['GET', 'PATCH', 'DELETE']) {
    const result = await request('reports', method, undefined, '__Host-nightsky=' + 'a'.repeat(43));
    assert.equal(result.status, 401);
    assert.match(result.headers.get('cache-control'), /no-store/);
  }
});

test('invalid or oversized inputs fail before persistence', async () => {
  const { request, data } = fixture();
  for (const input of [null, [], 'bad', {}, { ...bug, kind: 'other' }, { ...bug, message: '   ' },
    { ...bug, message: 'a'.repeat(4001) }, { ...bug, rating: 2 }, { ...bug, location: 'hidden' },
    ...[0, 6, 2.4, '4', null].map(rating => ({ ...bug, kind: 'feedback', rating }))]) {
    assert.ok([400, 422].includes((await request('reports', 'POST', input)).status));
  }
  assert.equal((await request('reports', 'POST', 'x'.repeat(25001))).status, 413);
  assert.equal((await request('reports', 'POST', bug, '', { 'content-type': 'text/plain' })).status, 415);
  assert.equal(data.size, 0);
});

test('requires the exact owner and password, rejects cross-site writes and absent configuration', async () => {
  const { request, env } = fixture();
  assert.equal((await request('session', 'POST', { ...owner, username: 'guest' })).status, 401);
  assert.equal((await request('session', 'POST', { ...owner, password: 'incorrect' })).status, 401);
  assert.equal((await request('session', 'POST', owner, '', { origin: 'https://elsewhere.test' })).status, 403);
  delete env.ADMIN_VERIFIER;
  assert.equal((await request('session', 'POST', owner)).status, 503);
  assert.equal((await request('reports', 'POST', bug)).status, 503);
});

test('session replaced on login, revoked on logout, expires after eight hours', async () => {
  const { request, login, advance } = fixture();
  const first = await login();
  const second = await login();
  const get = async cookie => (await request('reports', 'GET', undefined, cookie)).status;
  assert.equal(await get(first), 401);
  assert.equal(await get(second), 200);
  assert.equal((await request('session', 'DELETE', undefined, second)).status, 200);
  assert.equal(await get(second), 401);
  const third = await login();
  advance(28800000);
  assert.equal(await get(third), 401);
});

test('owner can triage and delete a report without extending its lifetime or mutating a session', async () => {
  const { request, login, advance, data } = fixture();
  await request('reports', 'POST', bug);
  const auth = await login();
  const page = async () => (await (await request('reports', 'GET', undefined, auth)).json()).reports;
  const [{ id }] = await page();
  assert.equal((await request('reports', 'DELETE', { id: '../auth/owner' }, auth)).status, 422);
  assert.equal((await request('reports', 'DELETE', { id }, auth, { origin: 'null' })).status, 403);
  advance(2 * 3600000);
  for (const resolved of [true, false]) {
    assert.equal((await request('reports', 'PATCH', { id, resolved }, auth)).status, 200);
    assert.equal((await page())[0].resolved, resolved);
    assert.equal(data.get('reports/' + id + '.json').options.ifMatch, 'v');
  }
  assert.equal((await request('reports', 'DELETE', { id }, auth)).status, 200);
  assert.deepEqual(await page(), []);
});
