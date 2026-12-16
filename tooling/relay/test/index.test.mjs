// The Worker in front of the Durable Object: which of a request's headers the
// object sees. Run with `node --test tooling/relay/test`.
import assert from 'node:assert/strict';
import { test } from 'node:test';

import worker from '../src/index.js';

const SECRET = 'a'.repeat(40);

/** An env whose one Durable Object records the requests it gets. */
function fakeEnv() {
  const seen = [];
  const env = {
    PHONES: {
      idFromName: (name) => name,
      get: (name) => ({
        fetch: async (request) => {
          seen.push({ name, request });
          return new Response('ok');
        },
      }),
    },
  };
  return { env, seen };
}

async function idFor(secret) {
  const { env, seen } = fakeEnv();
  await worker.fetch(
    new Request('https://relay.test/phone', {
      headers: { Authorization: `Bearer ${secret}`, Upgrade: 'websocket' },
    }),
    env,
  );
  return seen[0].name;
}

test('a browser request reaches the object as a browser, whatever it sends', async () => {
  const id = await idFor(SECRET);
  const { env, seen } = fakeEnv();
  await worker.fetch(
    new Request(`https://relay.test/${id}/ws`, {
      headers: {
        Upgrade: 'websocket',
        'X-Sennit-Phone': id,
        'X-Sennit-Path': '/other',
      },
    }),
    env,
  );
  assert.equal(seen.length, 1);
  assert.equal(seen[0].name, id);
  assert.equal(seen[0].request.headers.has('X-Sennit-Phone'), false);
  assert.equal(seen[0].request.headers.get('X-Sennit-Path'), '/ws');
});

test('a file request keeps only the path the Worker set', async () => {
  const id = await idFor(SECRET);
  const { env, seen } = fakeEnv();
  await worker.fetch(
    new Request(`https://relay.test/${id}/main.dart.js`, {
      headers: { 'x-sennit-phone': 'anything' },
    }),
    env,
  );
  assert.equal(seen[0].request.headers.has('X-Sennit-Phone'), false);
  assert.equal(seen[0].request.headers.get('X-Sennit-Path'), '/main.dart.js');
});

test('the phone, with its secret, reaches the object as the phone', async () => {
  const { env, seen } = fakeEnv();
  await worker.fetch(
    new Request('https://relay.test/phone', {
      headers: {
        Authorization: `Bearer ${SECRET}`,
        Upgrade: 'websocket',
        'X-Sennit-Path': '/ws',
      },
    }),
    env,
  );
  assert.equal(seen.length, 1);
  assert.equal(seen[0].request.headers.get('X-Sennit-Phone'), seen[0].name);
  assert.equal(seen[0].request.headers.has('X-Sennit-Path'), false);
});

test('without a secret nobody reaches the object as the phone', async () => {
  for (const auth of [undefined, 'Bearer short', `Basic ${SECRET}`]) {
    const { env, seen } = fakeEnv();
    const headers = { Upgrade: 'websocket', 'X-Sennit-Phone': 'x' };
    if (auth) headers.Authorization = auth;
    const response = await worker.fetch(
      new Request('https://relay.test/phone', { headers }),
      env,
    );
    assert.equal(response.status, 401);
    assert.equal(seen.length, 0);
  }
});

test('different secrets get different ids', async () => {
  assert.notEqual(await idFor(SECRET), await idFor('b'.repeat(40)));
  assert.match(await idFor(SECRET), /^[A-Za-z0-9_-]{22}$/);
});
