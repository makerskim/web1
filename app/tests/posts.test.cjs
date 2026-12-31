const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { resolve } = require('node:path');
const { test } = require('node:test');
const ts = require('typescript');
const zustand = require('zustand');

// Execute the actual store with the real Zustand implementation, but a
// deterministic posts API. No sign-in, database or family photos required.
const source = readFileSync(process.env.POSTS_SOURCE || resolve(__dirname, '../src/state/posts.ts'), 'utf8');
const { outputText } = ts.transpileModule(source, {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 },
});
const post = (n, albumId = 'a', createdAt = `2026-12-26T00:00:${String(n).padStart(2, '0')}.000Z`) => ({
  id: String(n).padStart(2, '0'), albumId, createdAt, caption: '', photos: [], likes: [], comments: [],
});
const seq = (from, to) => Array.from({ length: from - to + 1 }, (_, i) => post(from - i));
const ids = (from, to) => seq(from, to).map(p => p.id);
const defer = () => { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; };

function fixture() {
  const queue = [];
  const calls = [];
  const api = { posts: (album, opts, limit) => {
    calls.push({ album, opts, limit });
    assert.ok(queue.length, 'unexpected API call');
    return Promise.resolve(queue.shift());
  } };
  const exports = {};
  new Function('require', 'exports', outputText)(name => {
    if (name === 'zustand') return zustand;
    if (name === '../lib/api') return api;
    throw new Error(`Unexpected import: ${name}`);
  }, exports);
  const store = exports.usePosts;
  store.getState().reset('a');
  return { store, calls, enqueue: (...pages) => queue.push(...pages), state: () => store.getState() };
}

async function seed(f, page) { f.enqueue(page); await f.state().loadFirst(); }

test('a full refresh with no overlap resets pagination instead of skipping the gap', async () => {
  const f = fixture(); await seed(f, seq(4, 1));
  assert.equal(f.state().done, true);
  f.enqueue(seq(13, 6), seq(5, 1)); await f.state().refresh();
  assert.deepEqual(f.state().list, ids(13, 6));
  assert.equal(f.state().done, false);
  await f.state().loadMore();
  assert.equal(f.calls.at(-1).opts.after.id, '06');
  assert.deepEqual(f.state().list, ids(13, 1));
  assert.equal(f.state().done, true);
});

test('verified overlap retains the already-loaded older tail and cursor', async () => {
  const f = fixture(); await seed(f, seq(12, 5));
  f.enqueue(seq(4, 1)); await f.state().loadMore();
  f.enqueue(seq(14, 7)); await f.state().refresh();
  assert.deepEqual(f.state().list, ids(14, 1));
  assert.equal(f.state().done, true);
});

test('upload finishing during a refresh stays visible exactly once', async () => {
  const f = fixture(); await seed(f, seq(4, 1));
  const pending = defer(); f.enqueue(pending.promise); const refresh = f.state().refresh();
  f.state().prepend(post(5)); pending.resolve(seq(4, 1)); await refresh;
  assert.deepEqual(f.state().list, ids(5, 1));
  f.enqueue(seq(5, 1)); await f.state().refresh();
  assert.deepEqual(f.state().list, ids(5, 1));
});

test('a newer response cannot be overwritten by an older late response', async () => {
  const f = fixture(); await seed(f, seq(4, 1));
  const old = defer(), fresh = defer(); f.enqueue(old.promise, fresh.promise);
  const a = f.state().refresh(), b = f.state().refresh();
  fresh.resolve(seq(5, 1)); await b;
  old.resolve(seq(4, 1)); await a;
  assert.deepEqual(f.state().list, ids(5, 1));
});

test('a local deletion made during refresh is never resurrected by its snapshot', async () => {
  const f = fixture(); await seed(f, seq(4, 1));
  const pending = defer(); f.enqueue(pending.promise); const refresh = f.state().refresh();
  f.state().remove('04'); pending.resolve(seq(4, 1)); await refresh;
  assert.deepEqual(f.state().list, ids(3, 1));
  assert.equal(f.state().byId['04'], undefined);
});

test('short and empty responses remove absent posts but preserve an in-flight upload', async () => {
  const f = fixture(); await seed(f, seq(8, 1));
  f.enqueue(seq(3, 1)); await f.state().refresh();
  assert.deepEqual(f.state().list, ids(3, 1)); assert.equal(f.state().done, true);
  const pending = defer(); f.enqueue(pending.promise); const refresh = f.state().refresh();
  f.state().prepend(post(9)); pending.resolve([]); await refresh;
  assert.deepEqual(f.state().list, ['09']);
  f.enqueue([]); await f.state().refresh();
  assert.deepEqual(f.state().list, []); assert.equal(f.state().done, true);
});

test('album switches invalidate pending responses, even when switching back', async () => {
  const f = fixture(); await seed(f, seq(4, 1));
  const pending = defer(); f.enqueue(pending.promise); const refresh = f.state().refresh();
  f.state().reset('b'); f.state().reset('a');
  f.enqueue([post(7)]); await f.state().loadFirst();
  pending.resolve(seq(4, 1)); await refresh;
  assert.deepEqual(f.state().list, ['07']);
});

test('date filter rejects uploads outside the range and invalidates a stale refresh', async () => {
  const f = fixture(); await seed(f, seq(4, 1));
  const pending = defer(); f.enqueue(pending.promise); const refresh = f.state().refresh();
  f.enqueue([]); f.state().setPeriod('old', ['2026-01-01', '2026-01-02']);
  await new Promise(r => setImmediate(r));
  f.state().prepend(post(8)); f.state().prepend(post(9, 'b', '2026-01-01T12:00:00.000Z'));
  f.state().prepend(post(1, 'a', '2026-01-01T12:00:00.000Z'));
  pending.resolve(seq(4, 1)); await refresh;
  assert.deepEqual(f.state().list, ['01']);
  assert.deepEqual(f.state().range, ['2026-01-01', '2026-01-02']);
});

test('an in-flight loadMore is retried using the refreshed server cursor after a gap', async () => {
  const f = fixture(); await seed(f, seq(12, 5));
  const pending = defer(); f.enqueue(pending.promise); const more = f.state().loadMore();
  f.enqueue(seq(24, 17)); await f.state().refresh();
  f.enqueue(seq(16, 9)); pending.resolve(seq(4, 1)); await more;
  assert.equal(f.calls.at(-1).opts.after.id, '17');
  assert.deepEqual(f.state().list, ids(24, 9));
});

test('a local post is not used as a pagination cursor; matching times use descending ID', async () => {
  const f = fixture(); await seed(f, seq(12, 5));
  const same = post(20, 'a', post(12).createdAt);
  const pending = defer(); f.enqueue(pending.promise); const refresh = f.state().refresh();
  f.state().prepend(same); f.state().prepend(post(2));
  pending.resolve(seq(12, 5)); await refresh;
  assert.deepEqual(f.state().list, ['20', ...ids(12, 5), '02']);
  f.enqueue(seq(4, 1)); await f.state().loadMore();
  assert.equal(f.calls.at(-1).opts.after.id, '05');
  assert.deepEqual(f.state().list, ['20', ...ids(12, 1)]);
});
