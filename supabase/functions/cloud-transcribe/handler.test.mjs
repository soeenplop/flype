import test from 'node:test';
import assert from 'node:assert/strict';
import { createHandler } from './handler.mjs';

function makeFormRequest({ audio = new Uint8Array([1, 2, 3, 4]), language = 'de', duration = '5', token = 'valid-token' } = {}) {
  const form = new FormData();
  if (audio !== null) form.append('file', new File([audio], 'dictation.m4a', { type: 'audio/mp4' }));
  if (language !== null) form.append('language', language);
  if (duration !== null) form.append('duration', duration);
  return new Request('https://example.supabase.co/functions/v1/cloud-transcribe', {
    method: 'POST',
    headers: { apikey: 'pub-key', ...(token ? { Authorization: `Bearer ${token}` } : {}) },
    body: form,
  });
}

test('GET warms connections without counting quota', async () => {
  let preconnected = 0;
  let quotaCalls = 0;
  const handler = createHandler({
    supabaseURL: 'https://example.supabase.co',
    fetch: async () => { quotaCalls++; return new Response('{}'); },
    preconnect: async () => { preconnected++; },
    createTranscription: async () => ({ text: 'unused' }),
  });
  const response = await handler(new Request('https://example.supabase.co/functions/v1/cloud-transcribe', { method: 'GET' }));
  assert.equal(response.status, 405);
  assert.equal(preconnected, 1);
  assert.equal(quotaCalls, 0);
});

test('transcribes audio with gpt-4o-transcribe and shares quota', async () => {
  let quotaBody = null;
  let openAIParams = null;
  const handler = createHandler({
    supabaseURL: 'https://example.supabase.co',
    fetch: async (_url, init) => {
      quotaBody = JSON.parse(init.body);
      return new Response(JSON.stringify({ allowed: true, plan: 'pro' }), { status: 200 });
    },
    createTranscription: async params => {
      openAIParams = params;
      return { text: '  Hallo Welt.  ' };
    },
  });
  const response = await handler(makeFormRequest({ duration: '10', language: 'de' }));
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { text: 'Hallo Welt.' });
  assert.match(response.headers.get('Server-Timing') ?? '', /quota;dur=\d+, openai;dur=\d+/);
  assert.equal(quotaBody.p_characters, 150);
  assert.equal(openAIParams.model, 'gpt-4o-transcribe');
  assert.equal(openAIParams.language, 'de');
  assert.equal(openAIParams.response_format, 'json');
});

test('rejects invalid language or missing audio before calling quota', async () => {
  let quotaCalls = 0;
  const handler = createHandler({
    supabaseURL: 'https://example.supabase.co',
    fetch: async () => { quotaCalls++; return new Response('{}'); },
    createTranscription: async () => ({ text: 'unused' }),
  });
  assert.equal((await handler(makeFormRequest({ language: 'xx' }))).status, 400);
  assert.equal((await handler(makeFormRequest({ audio: null }))).status, 400);
  assert.equal((await handler(makeFormRequest({ audio: new Uint8Array([]) }))).status, 400);
  assert.equal(quotaCalls, 0);
});

test('maps auth and quota failures consistently with cloud-cleanup', async () => {
  const unauth = createHandler({
    supabaseURL: 'https://example.supabase.co',
    fetch: async () => new Response(null, { status: 401 }),
    createTranscription: async () => ({ text: 'unused' }),
  });
  assert.equal((await unauth(makeFormRequest())).status, 401);

  const weekly = createHandler({
    supabaseURL: 'https://example.supabase.co',
    fetch: async () => new Response(JSON.stringify({ allowed: false, scope: 'week', plan: 'free', retry_after: 3600 }), { status: 200 }),
    createTranscription: async () => ({ text: 'unused' }),
  });
  const limited = await weekly(makeFormRequest());
  assert.equal(limited.status, 429);
  assert.deepEqual(await limited.json(), { scope: 'week', plan: 'free' });
  assert.equal(limited.headers.get('Retry-After'), '3600');
});

test('returns 503 when OpenAI fails', async () => {
  const handler = createHandler({
    supabaseURL: 'https://example.supabase.co',
    fetch: async () => new Response(JSON.stringify({ allowed: true, plan: 'free' }), { status: 200 }),
    createTranscription: async () => { throw Object.assign(new Error('boom'), { status: 500 }); },
  });
  assert.equal((await handler(makeFormRequest())).status, 503);
});
