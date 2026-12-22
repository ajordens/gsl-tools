import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { constants } from 'node:fs';
import { access, mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { delimiter, join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('../bin/gsl-sync', import.meta.url));
const template = JSON.parse(await readFile(new URL('../templates/commit-messages-ruleset.json', import.meta.url), 'utf8'));
const slug = 'example-owner/example-repo';
const endpoint = `repos/${slug}`;
const head = 'a'.repeat(40);
const activePolicy = { ...template, id: 42, enforcement: 'active', source_type: 'Repository', source: slug };
const fakeGh = `#!/usr/bin/env node
const { appendFileSync, readFileSync } = require('node:fs');
const [api, path, hostFlag, host, methodFlag, method, ...rest] = process.argv.slice(2);
if (api !== 'api' || hostFlag !== '--hostname' || host !== 'github.com' || methodFlag !== '--method') process.exit(3);
const key = method + ' ' + path.split('?')[0];
const body = rest.includes('--input') ? JSON.parse(readFileSync(0, 'utf8')) : null;
appendFileSync(process.env.TEST_GH_CALLS, JSON.stringify({ key, body }) + '\\n');
const responses = JSON.parse(process.env.TEST_GH_RESPONSES);
if (!Object.hasOwn(responses, key)) {
  console.error('Unexpected request: ' + key);
  process.exit(4);
}
const response = responses[key];
if (response?.pages) {
  console.log(JSON.stringify(rest.includes('--slurp') ? response.pages : response.pages[0]));
} else if (response?.sequence) {
  const count = readFileSync(process.env.TEST_GH_CALLS, 'utf8').trim().split('\\n')
    .map((line) => JSON.parse(line)).filter((call) => call.key === key).length;
  console.log(JSON.stringify(response.sequence[Math.min(count, response.sequence.length) - 1]));
} else {
  console.log(JSON.stringify(response));
}
`;

async function fixture(t, {
  remote = `git@github.com:${slug}.git`, pushRemote, existing = [], base = 'trunk', publisher = 15368, files = {},
  unlinkedRun = false, sharedHead = false, laterPage = false, changedBeforeUpdate,
} = {}) {
  const cwd = await mkdtemp(join(tmpdir(), 'gsl-ruleset-'));
  t.after(() => rm(cwd, { recursive: true, force: true }));
  const gh = join(cwd, 'gh');
  const calls = join(cwd, 'gh-calls');
  await writeFile(gh, fakeGh, { mode: 0o755 });
  await writeFile(calls, '');
  for (const [file, content] of Object.entries(files)) await writeFile(join(cwd, file), content);
  const pr = (ref) => ({ head: { sha: head }, base: { ref, repo: { id: 123, full_name: slug } } });
  const run = { check_suite_id: 27, head_sha: head,
    pull_requests: unlinkedRun ? [] : sharedHead ? [pr('release'), pr('trunk')] : [pr(base)] };
  const pages = [{ workflow_runs: [run] }];
  if (laterPage) pages.unshift({ workflow_runs: [{ ...run, pull_requests: [pr('release')] }] });
  const responses = {
    [`GET ${endpoint}`]: { id: 123, full_name: slug, default_branch: 'trunk', permissions: { admin: true } },
    [`GET ${endpoint}/rulesets`]: [existing],
    [`GET ${endpoint}/rulesets/42`]: changedBeforeUpdate ? { sequence: [existing[0], changedBeforeUpdate] } : existing[0],
    [`GET ${endpoint}/actions/workflows/commit-messages.yml`]: { state: 'active' },
    [`GET ${endpoint}/actions/workflows/commit-messages.yml/runs`]: { pages },
    [`GET ${endpoint}/commits/${head}/pulls`]: [pr(unlinkedRun || sharedHead ? 'trunk' : base)],
    [`GET ${endpoint}/check-suites/27/check-runs`]: {
      check_runs: [{ name: 'commit-messages', conclusion: 'success', completed_at: new Date().toISOString(), app: { id: publisher } }],
    },
    [`POST ${endpoint}/rulesets`]: activePolicy,
    [`PUT ${endpoint}/rulesets/42`]: activePolicy,
  };
  const env = {
    ...process.env,
    GIT_CONFIG_GLOBAL: '/dev/null',
    GIT_CONFIG_NOSYSTEM: '1',
    PATH: [cwd, process.env.PATH].join(delimiter),
    TEST_GH_CALLS: calls,
    TEST_GH_RESPONSES: JSON.stringify(responses),
  };
  execFileSync('git', ['init', '-q'], { cwd, env });
  execFileSync('git', ['remote', 'add', 'origin', remote], { cwd, env });
  if (pushRemote) execFileSync('git', ['remote', 'set-url', '--push', 'origin', pushRemote], { cwd, env });
  const invoke = (...args) => spawnSync(process.execPath, [cli, '--cwd', cwd, ...args], { cwd, env, encoding: 'utf8' });
  return {
    cwd,
    invoke,
    run: (...args) => invoke('--enable-ruleset', ...args),
    changes: async () => (await readFile(calls, 'utf8')).split('\n').filter(Boolean).map((line) => JSON.parse(line))
      .filter(({ key }) => !key.startsWith('GET ')),
  };
}

test('previews ruleset creation without writing locally or remotely', async (t) => {
  const { run, cwd, changes } = await fixture(t);
  const result = run('--dry-run');
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /Would create and activate.+example-owner\/example-repo/u);
  assert.deepEqual(await changes(), []);
  await assert.rejects(readFile(join(cwd, 'commitlint.config.mjs')), { code: 'ENOENT' });
});

test('creates an active ruleset without stamping local files', async (t) => {
  const { run, cwd, changes } = await fixture(t, { remote: `https://github.com/${slug}.git` });
  const result = run();
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /https:\/\/github.com\/example-owner\/example-repo\/rules\/42/u);
  assert.deepEqual(await changes(), [{ key: `POST ${endpoint}/rulesets`, body: { ...template, enforcement: 'active' } }]);
  await assert.rejects(readFile(join(cwd, 'commitlint.config.mjs')), { code: 'ENOENT' });
});

test('activates an unchanged imported ruleset without overwriting its definition', async (t) => {
  const existing = {
    ...activePolicy,
    enforcement: 'disabled',
    rules: [{ ...template.rules[0], parameters: { ...template.rules[0].parameters, do_not_enforce_on_create: false } }],
  };
  const { run, changes } = await fixture(t, { existing: [existing] });
  const result = run();
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(await changes(), [{ key: `PUT ${endpoint}/rulesets/42`, body: { enforcement: 'active' } }]);
});

test('leaves a matching active ruleset alone', async (t) => {
  const { run, changes } = await fixture(t, { existing: [activePolicy], pushRemote: `https://github.com/${slug}` });
  const result = run();
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /already active/u);
  assert.deepEqual(await changes(), []);
});

test('checks later pages for a qualifying workflow run', async (t) => {
  const { run, changes } = await fixture(t, { laterPage: true });
  const result = run();
  assert.equal(result.status, 0, result.stderr);
  assert.equal((await changes())[0]?.key, `POST ${endpoint}/rulesets`);
});

test('does not activate a ruleset edited during preflight', async (t) => {
  const existing = { ...activePolicy, enforcement: 'disabled' };
  const changedBeforeUpdate = { ...existing, bypass_actors: [{ actor_id: 1 }] };
  const { run, changes } = await fixture(t, { existing: [existing], changedBeforeUpdate });
  const result = run();
  assert.equal(result.status, 1, result.stderr);
  assert.match(result.stderr, /differs/u);
  assert.deepEqual(await changes(), []);
});

for (const [reason, options, diagnostic] of [
  ['a customized ruleset', { existing: [{ ...activePolicy, enforcement: 'disabled', bypass_actors: [{ actor_id: 1 }] }] }, /differs/u],
  ['an inherited ruleset', { existing: [{ ...activePolicy, source_type: 'Organization' }] }, /inherited/u],
  ['a passing check on another branch', { base: 'release' }, /recent successful.+trunk/u],
  ['a passing run with no PR association', { unlinkedRun: true }, /recent successful.+trunk/u],
  ['two PRs targeting different branches on one run', { sharedHead: true }, /recent successful.+trunk/u],
  ['different fetch and push repositories', { pushRemote: 'https://github.com/another-owner/another-repo' }, /fetch and push URLs/u],
  ['a passing check from another app', { publisher: 1 }, /recent successful.+trunk/u],
  ['a non-GitHub origin', { remote: `https://example.org/${slug}` }, /GitHub\.com origin/u],
]) {
  test(`refuses to enable with ${reason}`, async (t) => {
    const { run, changes } = await fixture(t, options);
    const result = run();
    assert.equal(result.status, 1, result.stderr);
    assert.match(result.stderr, diagnostic);
    assert.deepEqual(await changes(), []);
  });
}

test('combines all selected actions in policy, hook, and ruleset order', async (t) => {
  const { invoke, cwd, changes } = await fixture(t, { files: {
    'package.json': JSON.stringify({ scripts: { 'lint:commits': 'commitlint' } }),
    'package-lock.json': '{}',
  } });
  const bin = join(cwd, 'node_modules/.bin');
  await mkdir(bin, { recursive: true });
  await writeFile(join(bin, 'commitlint'), '#!/bin/sh\nexit 0\n', { mode: 0o755 });

  const actions = ['--enable-policy-sync', '--enable-hook-installation', '--enable-ruleset'];
  const preview = invoke(...actions, '--branch', 'trunk', '--dry-run');
  assert.equal(preview.status, 0, preview.stderr);
  await assert.rejects(access(join(cwd, '.git/hooks/commit-msg')), { code: 'ENOENT' });
  await assert.rejects(access(join(cwd, '.github/workflows/commit-messages.yml')), { code: 'ENOENT' });
  assert.deepEqual(await changes(), []);

  const result = invoke(...actions, '--branch', 'trunk');
  assert.equal(result.status, 0, result.stderr);
  await access(join(cwd, '.git/hooks/commit-msg'), constants.X_OK);
  await access(join(cwd, '.github/workflows/commit-messages.yml'));
  assert.equal((await changes())[0]?.key, `POST ${endpoint}/rulesets`);
});

test('combines policy synchronization and ruleset activation without installing the hook', async (t) => {
  const { invoke, cwd, changes } = await fixture(t, { files: {
    'package.json': JSON.stringify({ scripts: { 'lint:commits': 'commitlint' } }),
    'package-lock.json': '{}',
  } });
  const result = invoke('--enable-ruleset', '--enable-policy-sync', '--branch', 'trunk');
  assert.equal(result.status, 0, result.stderr);
  await readFile(join(cwd, 'commitlint.config.mjs'));
  await readFile(join(cwd, '.github/workflows/commit-messages.yml'));
  await assert.rejects(readFile(join(cwd, '.git/hooks/commit-msg')), { code: 'ENOENT' });
  assert.deepEqual((await changes()).map(({ key }) => key), [`POST ${endpoint}/rulesets`]);
});

test('combines hook installation and ruleset activation without syncing policy files', async (t) => {
  const { invoke, cwd, changes } = await fixture(t);
  const configBefore = 'repository-specific config\n';
  const bin = join(cwd, 'node_modules/.bin');
  await mkdir(bin, { recursive: true });
  await writeFile(join(cwd, 'commitlint.config.mjs'), configBefore);
  await writeFile(join(bin, 'commitlint'), '#!/bin/sh\nexit 0\n', { mode: 0o755 });

  const result = invoke('--enable-ruleset', '--enable-hook-installation');
  assert.equal(result.status, 0, result.stderr);
  await readFile(join(cwd, '.git/hooks/commit-msg'));
  assert.equal(await readFile(join(cwd, 'commitlint.config.mjs'), 'utf8'), configBefore);
  await assert.rejects(readFile(join(cwd, '.github/workflows/commit-messages.yml')), { code: 'ENOENT' });
  assert.deepEqual((await changes()).map(({ key }) => key), [`POST ${endpoint}/rulesets`]);
});
