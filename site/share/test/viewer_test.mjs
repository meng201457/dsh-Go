// Checks the web viewer against the app, with small node stubs for display helpers:
//   - it opens a conversation file the app wrote (checksum, schema, pictures);
//   - its replay schedule equals the app's (app/test/replay/fixtures/timeline.json,
//     written by app/test/replay/replay_timeline_test.dart);
//   - it decrypts a hosted blob in the agreed format (DSG1 + IV + AES-GCM of gzip);
//   - broken or tampered input fails with the right short message.
// The opener check records async delivery at mount; it does not render a page.
//
//   node site/share/test/viewer_test.mjs

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { gzipSync } from 'node:zlib';
import { runInNewContext } from 'node:vm';

const here = dirname(fileURLToPath(import.meta.url));
await import(join(here, '..', 'viewer.js'));
const V = globalThis.DshgoViewer;
const fixture = JSON.parse(readFileSync(join(here, '..', '..', '..', 'app', 'test', 'replay', 'fixtures', 'timeline.json'), 'utf8'));

let passed = 0;
async function test(name, body) {
  await body();
  passed++;
  console.log('ok -', name);
}

await test('opens the file the app wrote', async () => {
  const { conversation, assets } = await V.openFile(fixture.file);
  assert.equal(conversation.title, '修复登录重复提交');
  assert.equal(conversation.model, 'deepseek-v4-pro');
  assert.equal(conversation.entries.length, 14);
  assert.deepEqual(conversation.entries.map((e) => e.type).slice(0, 4), ['turn', 'user', 'reply', 'tool']);
  const ids = Object.keys(assets);
  assert.equal(ids.length, 1);
  assert.ok(assets[ids[0]].startsWith('data:image/png;base64,'));
});

await test('replay schedule matches the app', async () => {
  const { conversation } = await V.openFile(fixture.file);
  const plan = V.timeline(conversation.entries);
  const want = fixture.timeline;
  assert.equal(plan.beats.length, want.beats.length);
  plan.beats.forEach((b, i) => {
    for (const [k, js] of [['start', 'start'], ['think', 'think'], ['end', 'end']]) {
      assert.ok(Math.abs(b[js] - want.beats[i][k]) < 1e-6, `beat ${i} ${k}: ${b[js]} vs ${want.beats[i][k]}`);
    }
  });
  assert.deepEqual(Object.keys(plan.turnEnds), Object.keys(want.turnEnds));
  for (const k of Object.keys(want.turnEnds)) assert.ok(Math.abs(plan.turnEnds[k] - want.turnEnds[k]) < 1e-6);
  assert.ok(Math.abs(plan.duration - want.duration) < 1e-6);
});

await test('initial autoplay respects full-text and pause choices', () => {
  function exercise(action) {
    function node(tag, text = '') {
      const n = {
        tagName: tag.toUpperCase(), children: [], ownText: text, attrs: {}, listeners: {}, dataset: {},
        style: { setProperty() {} },
        appendChild(child) { return this.insertBefore(child, null); },
        insertBefore(child, next) {
          if (child.parentNode) child.parentNode.removeChild(child);
          const at = this.children.indexOf(next);
          this.children.splice(at < 0 ? this.children.length : at, 0, child);
          child.parentNode = this;
          return child;
        },
        removeChild(child) { this.children.splice(this.children.indexOf(child), 1); child.parentNode = null; },
        replaceChild(child, old) { this.insertBefore(child, old); this.removeChild(old); },
        setAttribute(key, value) { this.attrs[key] = String(value); },
        addEventListener(type, listener) { this.listeners[type] = listener; },
        click() { this.listeners.click({ target: this }); },
        get childNodes() { return this.children; },
        get firstChild() { return this.children[0] || null; },
        get nextSibling() { return this.parentNode?.children[this.parentNode.children.indexOf(this) + 1] || null; },
        set textContent(value) { this.ownText = String(value); this.children = []; },
        get textContent() { return this.ownText + this.children.map((c) => c.textContent).join(''); },
      };
      n.classList = { add() {}, contains: (name) => (n.className || '').split(' ').includes(name) };
      return n;
    }
    const timers = new Map(), frames = new Map();
    let nextId = 1;
    const context = {
      document: {
        documentElement: { scrollHeight: 0 },
        createElement: (tag) => node(tag), createElementNS: (_, tag) => node(tag),
        createTextNode: (text) => node('#text', text), addEventListener() {}, removeEventListener() {},
      },
      window: { addEventListener() {}, scrollTo() {} },
      setTimeout: (fn) => { const id = nextId++; timers.set(id, fn); return id; },
      clearTimeout: (id) => timers.delete(id),
      requestAnimationFrame: (fn) => { const id = nextId++; frames.set(id, fn); return id; },
      cancelAnimationFrame: (id) => frames.delete(id),
    };
    // The real mount and click listeners run; timers only control event order, not elapsed time or layout.
    runInNewContext(readFileSync(join(here, '..', 'viewer.js'), 'utf8'), context);
    const viewer = context.window.DshgoViewer;
    const conv = viewer.readConversation(conversation({ entries: [
      { type: 'turn', t: 0, d: 500, end: 'completed' },
      { type: 'user', t: 0, text: 'Hello' },
      { type: 'reply', t: 100, d: 400, text: 'Ready' },
    ] }));
    const host = node('div');
    const control = viewer.mount(host, conv, { download: false, autoplay: action !== 'disabled' });
    const walk = (n) => [n, ...n.children.flatMap(walk)];
    if (action === 'full') walk(host).find((n) => n.tagName === 'BUTTON' && n.textContent === '全文').click();
    if (action === 'paused') {
      const play = walk(host).find((n) => n.className === 'dv-key');
      play.click();
      play.click();
    }
    const before = control.time;
    for (const [id, callback] of [...timers]) if (timers.delete(id)) callback();
    const result = { before, after: control.time, duration: control.duration, frames: frames.size };
    control.destroy();
    return result;
  }
  const [full, paused, automatic, disabled] = ['full', 'paused', 'automatic', 'disabled'].map(exercise);
  assert.ok(full.duration > 0);
  assert.equal(full.before, full.duration);
  assert.equal(full.after, full.duration);
  assert.equal(full.frames, 0);
  assert.equal(paused.after, paused.before);
  assert.equal(paused.frames, 0);
  assert.equal(automatic.frames, 1);
  assert.equal(disabled.frames, 0);
});

await test('a tampered file or picture is refused', async () => {
  const env = JSON.parse(fixture.file);
  const code = env.code;
  const flipped = code.slice(0, 10) + (code[10] === 'A' ? 'B' : 'A') + code.slice(11);
  await assert.rejects(V.openFile(JSON.stringify({ ...env, code: flipped })), /format/);
  const id = Object.keys(env.assets)[0];
  const swapped = { ...env, assets: { [id]: { ...env.assets[id], data: Buffer.from([1, 2, 3]).toString('base64') } } };
  const { assets } = await V.openFile(JSON.stringify(swapped));
  assert.deepEqual(assets, {});
  await assert.rejects(V.openFile('{"hello":1}'), /format/);
  // A reserved DEFLATE block type fails after the stream was constructed.
  await assert.rejects(V.decodeCode('Bw.AAAAAAAA'), (error) => {
    assert.equal(error.message, 'format');
    assert.equal(V.errorText(error), '这个文件不完整或已损坏');
    return true;
  });
});

async function encrypt(text, rawKey) {
  const key = await crypto.subtle.importKey('raw', rawKey, { name: 'AES-GCM' }, false, ['encrypt']);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, key, gzipSync(Buffer.from(text, 'utf8'))));
  const out = new Uint8Array(4 + 12 + ct.length);
  out.set([0x44, 0x53, 0x47, 0x31]);
  out.set(iv, 4);
  out.set(ct, 16);
  return out;
}

const b64url = (bytes) => Buffer.from(bytes).toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');

await test('unsupported raw decompression asks for a newer browser', async () => {
  const NativeDecompressionStream = globalThis.DecompressionStream;
  const raw = crypto.getRandomValues(new Uint8Array(32));
  const blob = await encrypt(fixture.file, raw);
  const browserError = (error) => {
    assert.equal(V.errorText(error), '这个浏览器打不开，换个新版浏览器试试');
    assert.equal(error.message, 'browser');
    return true;
  };
  try {
    globalThis.DecompressionStream = undefined;
    await assert.rejects(V.openFile(fixture.file), browserError);
    // Model an API that supports gzip/deflate but rejects deflate-raw.
    globalThis.DecompressionStream = class {
      constructor(format) {
        if (format === 'deflate-raw') throw new TypeError('Unsupported compression format');
        return new NativeDecompressionStream(format);
      }
    };
    assert.equal(await V.decryptHosted(blob.buffer, b64url(raw)), fixture.file);
    await assert.rejects(V.openFile(fixture.file), browserError);
  } finally {
    globalThis.DecompressionStream = NativeDecompressionStream;
  }
});

await test('hosted links: fetch, decrypt with the key after #, open', async () => {
  const raw = crypto.getRandomValues(new Uint8Array(32));
  const blob = await encrypt(fixture.file, raw);
  assert.equal(await V.decryptHosted(blob.buffer, b64url(raw)), fixture.file);
  const seen = [];
  const fetchOk = async (url, init) => {
    seen.push([url, init.credentials]);
    return new Response(blob, { status: 200, headers: { 'Content-Type': 'application/octet-stream' } });
  };
  const opened = await V.openHosted('a1B2c3D4e5', b64url(raw), fetchOk);
  assert.deepEqual(seen, [['/api/v1/c/a1B2c3D4e5', 'omit']]);
  assert.equal(opened.conversation.entries.length, 14);
  assert.equal(opened.fileText, fixture.file);
  assert.equal(Object.keys(opened.assets).length, 1);
});

await test('hosted links: wrong key, missing blob, network, bad magic', async () => {
  const raw = crypto.getRandomValues(new Uint8Array(32));
  const blob = await encrypt(fixture.file, raw);
  const other = b64url(crypto.getRandomValues(new Uint8Array(32)));
  await assert.rejects(V.decryptHosted(blob.buffer, other), /key/);
  await assert.rejects(V.decryptHosted(blob.buffer, 'short'), /key|format/);
  const bad = blob.slice();
  bad[0] = 0x58;
  await assert.rejects(V.decryptHosted(bad.buffer, b64url(raw)), /format/);
  await assert.rejects(V.openHosted('a1B2c3D4e5', b64url(raw), async () => new Response(bad)), /format/);
  await assert.rejects(V.openHosted('a1B2c3D4e5', b64url(raw), async () => new Response('', { status: 404 })), /gone/);
  await assert.rejects(V.openHosted('a1B2c3D4e5', b64url(raw), async () => { throw new TypeError('offline'); }), /network/);
  assert.equal(V.errorText(new Error('gone')), '链接已过期或被删除');
  assert.equal(V.errorText(new Error('key')), '链接不完整');
});

await test('hosted links: body read failure is a network error', async () => {
  let pulls = 0;
  const body = new ReadableStream({
    pull(controller) {
      if (++pulls === 1) controller.enqueue(Uint8Array.of(0x44, 0x53, 0x47, 0x31));
      else controller.error(new TypeError('connection reset'));
    },
  }, { highWaterMark: 0 });
  await assert.rejects(V.openHosted('a1B2c3D4e5', b64url(new Uint8Array(32)), async () =>
    new Response(body, { status: 200 })), (error) => {
    assert.equal(V.errorText(error), '没能打开，检查网络后重试');
    assert.equal(error.message, 'network');
    return true;
  });
  assert.equal(pulls, 2);
});

await test('hosted links reject gzip output over the byte limit', async () => {
  const limit = 64 * 1024 * 1024;
  const envelope = JSON.parse(fixture.file);
  envelope.name = '中'.repeat(Math.floor(limit / 3) + 1);
  const text = JSON.stringify(envelope);
  assert.ok(text.length < limit);
  assert.ok(Buffer.byteLength(text, 'utf8') > limit);
  const raw = crypto.getRandomValues(new Uint8Array(32));
  const blob = await encrypt(text, raw);
  assert.ok(blob.length < 20 * 1024 * 1024);
  await assert.rejects(V.decryptHosted(blob.buffer, b64url(raw)), /format/);
});

await test('newer files ask for an update', async () => {
  const body = { v: 2, kind: 'conversation', schema: 2, title: 'x', start: '2026-10-24T00:00:00Z', entries: [] };
  await assert.rejects(Promise.resolve().then(() => V.readConversation(body)), /newer/);
  assert.equal(V.errorText(new Error('newer')), '需要更新 dsh-go 才能打开');
});


function conversation(overrides = {}) {
  return { v: 1, kind: 'conversation', schema: 1, title: 'Synthetic', start: '2026-10-24T00:00:00Z', entries: [], ...overrides };
}

await test('bounded conversation strings preserve Unicode pairs and their existing budgets', () => {
  for (const [field, max] of [['title', 120], ['model', 80], ['app', 40]]) {
    const split = 'a'.repeat(max - 2) + '😀x';
    const actual = V.readConversation(conversation({ [field]: '  ' + split + '  ' }))[field];
    assert.equal(actual, 'a'.repeat(max - 2) + '…', field);
    assert.ok(actual.isWellFormed(), field);
    assert.ok(actual.length <= max, field);
    assert.equal(V.readConversation(conversation({ [field]: 'a'.repeat(max - 2) + '😀' }))[field], 'a'.repeat(max - 2) + '😀');
    assert.equal(V.readConversation(conversation({ [field]: 'a'.repeat(max + 1) }))[field], 'a'.repeat(max - 1) + '…');
  }
  for (const [field, max] of [['text', 400000], ['source', 32]]) {
    const actual = V.readConversation(conversation({ entries: [{ type: 'user', [field]: 'a'.repeat(max - 1) + '😀x' }] })).entries[0][field];
    assert.equal(actual, 'a'.repeat(max - 1) + '…', field);
    assert.ok(actual.isWellFormed(), field);
    assert.ok(actual.length <= max + 1, field);
  }
  assert.equal(V.readConversation(conversation({ entries: [{ type: 'turn', end: 'a'.repeat(33) }] })).entries[0].end, 'a'.repeat(32) + '…');
});

await test('paragraph-ending backslashes remain literal while hard breaks still render', () => {
  function node(tag, text = '') {
    return {
      tag, children: [], ownText: text,
      appendChild(child) { this.children.push(child); return child; },
      set textContent(value) { this.ownText = value; this.children = []; },
      get textContent() { return this.ownText + this.children.map((c) => c.textContent).join(''); },
    };
  }
  const context = { document: { createElement: (tag) => node(tag), createTextNode: (text) => node('#text', text) } };
  // The public renderer runs unchanged; nodes record text and explicit line breaks.
  runInNewContext(readFileSync(join(here, '..', 'viewer.js'), 'utf8'), context);
  const cases = [
    { source: 'Path C:\\', blocks: [['p', 'Path C:\\', 0]] },
    { source: 'First line\nPath C:\\', blocks: [['p', 'First line\nPath C:\\', 0]] },
    { source: 'Path C:\\\n\nNext', blocks: [['p', 'Path C:\\', 0], ['p', 'Next', 0]] },
    { source: 'Path C:\\\n# Next', blocks: [['p', 'Path C:\\', 0], ['h1', 'Next', 0]] },
    { source: 'First\\\nNext', blocks: [['p', 'FirstNext', 1]] },
    { source: 'First  \nNext', blocks: [['p', 'FirstNext', 1]] },
    { source: 'First\nNext', blocks: [['p', 'First\nNext', 0]] },
  ];
  const actual = cases.map(({ source }) => {
    const reply = context.DshgoViewer.readConversation(conversation({ entries: [{ type: 'reply', text: source }] })).entries[0];
    assert.equal(reply.text, source);
    const parent = node('root');
    context.DshgoViewer.markdown(reply.text, parent);
    return parent.children.map((block) => [block.tag, block.textContent, block.children.filter((c) => c.tag === 'br').length]);
  });
  assert.deepEqual(actual, cases.map(({ blocks }) => blocks));
});

await test('export filename keeps complete Unicode pairs after existing cleaning', () => {
  // Expose the actual private function only in this VM, without a product API change.
  const source = readFileSync(join(here, '..', 'viewer.js'), 'utf8');
  const anchor = 'root.DshgoViewer = {';
  assert.equal(source.split(anchor).length, 2);
  const context = {};
  runInNewContext(source.replace(anchor, anchor + '\n fileNameForTest: fileName,'), context);
  const fileName = context.DshgoViewer.fileNameForTest;
  assert.equal(fileName('a'.repeat(39) + '😀x'), 'a'.repeat(39) + '.dshgo');
  assert.equal(fileName('a'.repeat(38) + '😀x'), 'a'.repeat(38) + '😀.dshgo');
  assert.equal(fileName('a'.repeat(41)), 'a'.repeat(40) + '.dshgo');
  assert.equal(fileName(' / ' + 'a'.repeat(39) + '😀x'), 'a'.repeat(39) + '.dshgo');
  assert.equal(fileName(' /:*?"<>| '), '对话.dshgo');
  assert.ok(fileName('a'.repeat(39) + '😀x').isWellFormed());
});

await test('thinking preview keeps complete Unicode pairs and the full body', () => {
  const source = readFileSync(join(here, '..', 'viewer.js'), 'utf8');
  const anchor = '  function mount(host, conv, opts) {';
  assert.equal(source.split(anchor).length, 2);
  function node() {
    return { children: [], style: {}, setAttribute() {}, addEventListener() {},
      appendChild(child) { this.children.push(child); return child; } };
  }
  const context = { document: { documentElement: {}, createElement: node, createElementNS: node } };
  // Enter the real nested renderer in this VM without mounting the replay controls.
  runInNewContext(source.replace(anchor, anchor + '\n var openKeys = {}; return thinkRow("preview", opts.text, false, 0);'), context);
  for (const [text, expected] of [
    ['a'.repeat(161), 'a'.repeat(160)],
    ['a'.repeat(158) + '😀x', 'a'.repeat(158) + '😀'],
    ['a'.repeat(159) + '😀x', 'a'.repeat(159)],
  ]) {
    const thought = context.DshgoViewer.readConversation(conversation({ entries: [{ type: 'reply', think: text }] })).entries[0].think;
    const row = context.DshgoViewer.mount(null, null, { text: thought });
    const preview = row.children[0].children.find((child) => child.className === 'dv-detail').textContent;
    assert.equal(preview, expected);
    assert.ok(preview.isWellFormed());
    assert.ok(preview.length <= 160);
    assert.equal(row.children[1].children[0].textContent, text);
  }
});

await test('only the latest file selection may deliver a result', async () => {
  const source = readFileSync(join(here, '..', 'viewer.js'), 'utf8');
  const mount = '  function mount(host, conv, opts) {';
  const end = "    document.addEventListener('drop', drop);\n  }";
  assert.equal(source.split(mount).length, 2);
  assert.equal(source.split(end).length, 2);
  // Keep the real take/openFile; only expose its promise and record mount's inputs.
  const bridged = source
    .replace(mount, mount + '\n    host.mounts.push({ conv: conv, assets: opts.assets, fileText: opts.fileText }); return;')
    .replace(end, "    document.addEventListener('drop', drop);\n    return take;\n  }");
  const code = JSON.parse(fixture.file).code;
  const results = [];
  for (const [lateText, tooLarge] of [[code, false], ['{"hello":1}', true], [code, true]]) {
    const nodes = [], titles = [], detached = [];
    const node = () => ({ appendChild() {}, addEventListener() {} });
    const document = {
      createElement() { const n = node(); nodes.push(n); return n; },
      addEventListener() {},
      removeEventListener(type) { detached.push(type); },
      set title(value) { titles.push(value); },
    };
    const context = { document, Blob, DecompressionStream, TextDecoder, crypto, atob, btoa };
    runInNewContext(bridged, context);
    const host = { ...node(), mounts: [] };
    const take = context.DshgoViewer.opener(host);
    const error = nodes.find((n) => n.className === 'dv-error');
    let release;
    const old = take({ size: code.length, text: () => new Promise((resolve) => { release = resolve; }) });
    await take({ size: tooLarge ? 32 * 1024 * 1024 + 1 : fixture.file.length, text: async () => fixture.file });
    release(lateText);
    await old; // Observe the old completion, not just the instant B finishes.
    results.push({
      mounts: host.mounts.map(({ conv, assets, fileText }) => ({
        title: conv.title, entries: conv.entries.length, images: Object.keys(assets).length, latestText: fileText === fixture.file,
      })),
      titles, detached, error: error.hidden ? null : error.textContent,
    });
  }
  assert.deepEqual(results, [
    {
      mounts: [{ title: '修复登录重复提交', entries: 14, images: 1, latestText: true }],
      titles: ['修复登录重复提交 · dsh-go'], detached: ['dragenter', 'dragover', 'dragleave', 'drop'], error: null,
    },
    { mounts: [], titles: [], detached: [], error: '文件太大' },
    { mounts: [], titles: [], detached: [], error: '文件太大' },
  ]);
});

await test('fenced code highlights only registered languages and tokens', () => {
  function element(tag, text = '') {
    const children = [];
    return {
      tag, children, className: '',
      appendChild(child) { children.push(child); return child; },
      addEventListener() {},
      set textContent(value) { text = String(value); children.length = 0; },
      get textContent() { return text + children.map((child) => child.textContent).join(''); },
    };
  }
  const context = {
    document: {
      createElement: (tag) => element(tag),
      createTextNode: (text) => element('#text', text),
    },
  };
  runInNewContext(readFileSync(join(here, '..', 'viewer.js'), 'utf8'), context);
  const code = 'constructor toString __proto__ hasOwnProperty valueOf ordinary const true 42';
  const languages = ['unknown-language', 'constructor', '__proto__', 'toString', 'js', 'javascript'];
  const actual = languages.map((language) => {
    const host = element('div');
    context.DshgoViewer.markdown('```' + language + '\n' + code + '\n```', host);
    const rendered = host.children[0].children[1].children[0];
    assert.equal(rendered.tag, 'code');
    assert.equal(rendered.textContent, code);
    return { language, tokens: rendered.children.filter((child) => child.className).map((child) => [child.textContent, child.className]) };
  });
  const known = [['const', 'dv-k'], ['true', 'dv-n'], ['42', 'dv-n']];
  assert.deepEqual(actual, [
    { language: 'unknown-language', tokens: [] },
    { language: 'constructor', tokens: [] },
    { language: '__proto__', tokens: [] },
    { language: 'toString', tokens: [] },
    { language: 'js', tokens: known },
    { language: 'javascript', tokens: known },
  ]);
});

await test('code fences close only with the same marker and sufficient length', () => {
  function node(tag, text = '') {
    return {
      tag, children: [], ownText: text,
      appendChild(child) { this.children.push(child); return child; },
      addEventListener() {},
      set textContent(value) { this.ownText = value; this.children = []; },
      get textContent() { return this.ownText + this.children.map((c) => c.textContent).join(''); },
    };
  }
  const context = { document: { createElement: (tag) => node(tag), createTextNode: (text) => node('#text', text) } };
  // Real markdown/codeBlock run unchanged; nodes record text and block membership, not layout.
  runInNewContext(readFileSync(join(here, '..', 'viewer.js'), 'utf8'), context);
  const cases = [
    { lines: ['```text', 'alpha', '```', 'outside'], language: 'text', body: 'alpha' },
    { lines: ['~~~text', 'alpha', '~~~~~', 'outside'], language: 'text', body: 'alpha' },
    {
      lines: ['````markdown', '```js', "console.log('hi');", '```', '````', 'outside'],
      language: 'markdown', body: "```js\nconsole.log('hi');\n```",
    },
    { lines: ['```text', 'before', '```~~~', 'after', '```', 'outside'], language: 'text', body: 'before\n```~~~\nafter' },
  ];
  const actual = cases.map(({ lines }) => {
    const parent = node('root');
    context.DshgoViewer.markdown(lines.join('\n'), parent);
    return parent.children.map((child) => child.className === 'dv-code'
      ? { kind: 'code', language: child.children[0].children[0].textContent, text: child.children[1].children[0].textContent }
      : { kind: child.tag, text: child.textContent });
  });
  assert.deepEqual(actual, cases.map(({ language, body }) => [
    { kind: 'code', language, text: body }, { kind: 'p', text: 'outside' },
  ]));
});

await test('streaming repair treats fences the way the renderer does', () => {
  // A shorter fence inside a longer one is code, so its text is left alone.
  assert.equal(V.repairStream('````text\n```\nvalue **'), '````text\n```\nvalue **');
  assert.equal(V.repairStream('```text\n~~~\nvalue **'), '```text\n~~~\nvalue **');
  // Once the block is closed, an unfinished bold run outside it is completed.
  assert.equal(V.repairStream('````text\n```\n````\nvalue **'), '````text\n```\n````\nvalue ****');
});

console.log(`${passed} passed`);
