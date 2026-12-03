const MODEL = 'gpt-4o-transcribe';
const MAX_AUDIO_BYTES = 10 * 1024 * 1024;
const MAX_DURATION_SECONDS = 120;
const CHARS_PER_SECOND = 15;
const MAX_QUOTA_CHARACTERS = 5_000;
const LANGUAGES = new Set(['de', 'en', 'fr', 'it', 'es', 'nl']);

const json = (status, body, headers = {}) => new Response(JSON.stringify(body), {
  status,
  headers: { 'Content-Type': 'application/json', ...headers },
});

function serverTiming(timings) {
  return Object.entries(timings).map(([name, ms]) => `${name};dur=${Math.round(ms)}`).join(', ');
}

function quotaCharacters(fileSize, durationRaw) {
  const duration = typeof durationRaw === 'string' && durationRaw.trim().length > 0 ? Number(durationRaw) : NaN;
  if (Number.isFinite(duration) && duration > 0) {
    const clamped = Math.min(MAX_DURATION_SECONDS, duration);
    return Math.max(1, Math.min(MAX_QUOTA_CHARACTERS, Math.round(clamped * CHARS_PER_SECOND)));
  }
  return Math.max(1, Math.min(MAX_QUOTA_CHARACTERS, Math.ceil(fileSize / 400)));
}

// Never log audio, filenames, or transcript text, not even when a request fails.
export function createHandler({ supabaseURL, fetch, createTranscription, preconnect, now = () => performance.now() }) {
  let warming = null;
  const warm = () => (warming ??= Promise.allSettled([preconnect?.()]));
  return async request => {
    // The apps send a GET when recording starts to warm this function and its connections without counting quota.
    if (request.method === 'GET') {
      await warm();
      return new Response(null, { status: 405 });
    }
    if (request.method !== 'POST') return new Response(null, { status: 405 });
    if (!createTranscription) return new Response(null, { status: 503 });

    const contentLength = Number(request.headers.get('content-length') ?? '0');
    if (Number.isFinite(contentLength) && contentLength > MAX_AUDIO_BYTES + 65_536) {
      return new Response(null, { status: 400 });
    }

    let form;
    try {
      form = await request.formData();
    } catch {
      return new Response(null, { status: 400 });
    }

    const file = form.get('file');
    const language = form.get('language');
    const duration = form.get('duration');
    if (!(file instanceof File) || file.size === 0 || file.size > MAX_AUDIO_BYTES) {
      return new Response(null, { status: 400 });
    }
    if (typeof language !== 'string' || !LANGUAGES.has(language)) {
      return new Response(null, { status: 400 });
    }
    const characters = quotaCharacters(file.size, duration);

    const timings = {};
    warm();
    let started = now();
    const quota = await fetch(`${supabaseURL}/rest/v1/rpc/flype_take_cleanup_quota`, {
      method: 'POST',
      headers: {
        apikey: request.headers.get('apikey') ?? '',
        Authorization: request.headers.get('Authorization') ?? '',
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ p_characters: characters }),
    });
    if (quota.status === 401 || quota.status === 403) return new Response(null, { status: 401 });
    if (!quota.ok) return new Response(null, { status: 503 });
    const decision = await quota.json();
    timings.quota = now() - started;
    if (!decision.allowed) {
      if (decision.scope === 'service') return new Response(null, { status: 503 });
      return json(429, { scope: decision.scope, plan: decision.plan ?? 'free' }, {
        'Retry-After': String(decision.retry_after ?? 60),
      });
    }

    let response;
    started = now();
    try {
      response = await createTranscription({
        model: MODEL,
        file,
        language,
        response_format: 'json',
      });
    } catch (error) {
      console.error('cloud-transcribe: OpenAI request failed', error?.status ?? 'network', `${Math.round(now() - started)}ms`);
      return new Response(null, { status: 503 });
    }

    timings.openai = now() - started;
    console.log('cloud-transcribe: timing', JSON.stringify({
      quotaMs: Math.round(timings.quota),
      openaiMs: Math.round(timings.openai),
      bytes: file.size,
    }));

    const text = typeof response?.text === 'string' ? response.text.trim() : null;
    if (text === null) return new Response(null, { status: 502 });
    return json(200, { text }, { 'Server-Timing': serverTiming(timings) });
  };
}
