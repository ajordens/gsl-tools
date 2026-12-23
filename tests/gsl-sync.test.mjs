import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { constants } from 'node:fs';
import { access, mkdir, mkdtemp, readFile, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { delimiter, join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('../bin/gsl-sync', import.meta.url));
const config = 'commitlint.config.mjs';
const workflow = '.github/workflows/commit-messages.yml';
const env = { ...process.env, GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1' };
const fakeGum = `#!/usr/bin/env node
const { appendFileSync } = require('node:fs');
appendFileSync(process.env.TEST_GUM_ARGS, JSON.stringify(process.argv.slice(2)) + '\\n');
process.stdout.write(process.env.TEST_GUM_OUTPUT || '');
process.exit(Number(process.env.TEST_GUM_STATUS || 0));
`;

async function fixture(t, { manager = 'npm', testScript, npmLockfile = 'package-lock.json' } = {}) {
  const cwd = await mkdtemp(join(tmpdir(), 'gsl-sync-policy-'));
  t.after(() => rm(cwd, { recursive: true, force: true }));
  function git(...args) {
    const result = spawnSync('git', args, { cwd, env, encoding: 'utf8' });
    assert.equal(result.status, 0, result.stderr);
  }
  git('init', '-q');
  const isPnpm = manager === 'pnpm';
  await writeFile(join(cwd, 'package.json'), JSON.stringify({
    name: '@gsl/example',
    packageManager: isPnpm ? 'pnpm@12.26.0' : undefined,
    scripts: { 'lint:commits': 'commitlint', 'test:commits': testScript },
  }));
  await writeFile(join(cwd, isPnpm ? 'pnpm-lock.yaml' : npmLockfile), '');
  if (isPnpm) await writeFile(join(cwd, 'pnpm-workspace.yaml'), '');
  const invoke = (...args) => spawnSync(process.execPath, [cli, '--cwd', cwd, ...args], { env, encoding: 'utf8' });
  return {
    cwd,
    env,
    git,
    invoke,
    sync: (...args) => invoke('--enable-policy-sync', ...args),
    read: (file) => readFile(join(cwd, file), 'utf8'),
  };
}

function runInTerminal(cwd, terminalEnv, args) {
  const command = [process.execPath, cli, '--cwd', cwd, ...args];
  const scriptArgs = process.platform === 'darwin'
    ? ['-q', '/dev/null', ...command]
    : ['-q', '-c', command.map((part) => `'${part.replaceAll("'", "'\\''")}'`).join(' '), '/dev/null'];
  return spawnSync('script', scriptArgs, {
    cwd, env: terminalEnv, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'],
  });
}

test('previews without writes and stamps an npm workflow for the remote default branch', async (t) => {
  const { cwd, git, sync, read } = await fixture(t, { npmLockfile: 'npm-shrinkwrap.json' });
  git('symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/master');
  const preview = sync('--dry-run');
  assert.equal(preview.status, 0, preview.stderr);
  assert.match(preview.stdout, /Would create.+commitlint\.config\.mjs/u);
  await assert.rejects(read(config), { code: 'ENOENT' });
  await assert.rejects(read(workflow), { code: 'ENOENT' });

  const install = sync();
  assert.equal(install.status, 0, install.stderr);
  const installed = await read(workflow);
  assert.match(installed, /branches: \["master"\]/u);
  assert.match(installed, /npm ci --ignore-scripts/u);
  assert.match(installed, /npm run lint:commits -- /u);
  assert.doesNotMatch(installed, /run: npm run test:commits/u);
  await assert.rejects(access(join(cwd, '.git/hooks/commit-msg')), { code: 'ENOENT' });
  const repeat = sync();
  assert.equal(repeat.status, 0, repeat.stderr);
  assert.match(repeat.stdout, /Already up to date/u);
});

test('stamps a pnpm workspace workflow and can delegate local hook installation', async (t) => {
  const { cwd, sync, read } = await fixture(t, { manager: 'pnpm', testScript: 'node --test' });
  const bin = join(cwd, 'node_modules/.bin');
  await mkdir(bin, { recursive: true });
  await writeFile(join(bin, 'commitlint'), '#!/bin/sh\nexit 0\n', { mode: 0o755 });
  const result = sync('--branch', 'release/next+stable', '--enable-hook-installation');
  assert.equal(result.status, 0, result.stderr);
  const installed = await read(workflow);
  assert.match(installed, /branches: \["release\/next\\\\\+stable"\]/u);
  assert.match(installed, /corepack prepare pnpm@12\.26\.0 --activate/u);
  assert.match(installed, /pnpm install --frozen-lockfile --ignore-scripts --filter @gsl\/example/u);
  assert.match(installed, /pnpm run test:commits/u);
  assert.match(installed, /pnpm run lint:commits "/u);
  await access(join(cwd, '.git/hooks/commit-msg'), constants.X_OK);
});

test('installs the hook independently without syncing policy files', async (t) => {
  const { cwd, invoke } = await fixture(t);
  const configBefore = 'repository-specific commitlint config\n';
  await writeFile(join(cwd, config), configBefore);
  const bin = join(cwd, 'node_modules/.bin');
  await mkdir(bin, { recursive: true });
  await writeFile(join(bin, 'commitlint'), '#!/bin/sh\nexit 0\n', { mode: 0o755 });

  const preview = invoke('--enable-hook-installation', '--dry-run');
  assert.equal(preview.status, 0, preview.stderr);
  assert.match(preview.stdout, /Would run gsl-install-commit-msg-hook/u);
  await assert.rejects(access(join(cwd, '.git/hooks/commit-msg')), { code: 'ENOENT' });

  const result = invoke('--enable-hook-installation');
  assert.equal(result.status, 0, result.stderr);
  await access(join(cwd, '.git/hooks/commit-msg'), constants.X_OK);
  assert.equal(await readFile(join(cwd, config), 'utf8'), configBefore);
  await assert.rejects(access(join(cwd, '.github/workflows/commit-messages.yml')), { code: 'ENOENT' });
});

test('does not auto-enable policy sync when hook installation prerequisites are missing', async (t) => {
  const { cwd, invoke } = await fixture(t);
  const result = invoke('--enable-hook-installation');
  assert.equal(result.status, 1, result.stderr);
  assert.match(result.stderr, /Commitlint config is missing/u);
  await assert.rejects(access(join(cwd, config)), { code: 'ENOENT' });
  await assert.rejects(access(join(cwd, '.github/workflows/commit-messages.yml')), { code: 'ENOENT' });
});

test('requires an action flag when no terminal is available', async (t) => {
  const { cwd, invoke } = await fixture(t);
  const result = invoke();
  assert.equal(result.status, 1, result.stderr);
  assert.match(result.stderr, /Use --enable-policy-sync, --enable-hook-installation, or --enable-ruleset without a terminal/u);
  await assert.rejects(access(join(cwd, config)), { code: 'ENOENT' });
});

test('rejects policy options when policy synchronization is not selected', async (t) => {
  const { cwd, invoke } = await fixture(t);
  const result = invoke('--enable-hook-installation', '--branch', 'trunk');
  assert.equal(result.status, 1, result.stderr);
  assert.match(result.stderr, /require policy synchronization to be selected/u);
  await assert.rejects(access(join(cwd, config)), { code: 'ENOENT' });
  await assert.rejects(access(join(cwd, '.git/hooks/commit-msg')), { code: 'ENOENT' });
});

test('rejects the removed blanket flag and omits it from help', async (t) => {
  const { invoke } = await fixture(t);
  const result = invoke('--enable-git-checks');
  assert.equal(result.status, 1);
  assert.match(result.stderr, /Unknown option '--enable-git-checks'/u);
  const help = invoke('--help');
  assert.equal(help.status, 0, help.stderr);
  assert.doesNotMatch(help.stdout, /enable-git-checks/u);
  assert.match(help.stdout, /--enable-policy-sync/u);
  assert.match(help.stdout, /--enable-hook-installation/u);
  assert.match(help.stdout, /--enable-ruleset/u);
});

test('runs the no-flags interactive picker and previews its selected action', async (t) => {
  const { cwd, env: fixtureEnv, git } = await fixture(t);
  git('symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/main');
  const argsPath = join(cwd, 'gum-args');
  await writeFile(join(cwd, 'gum'), fakeGum, { mode: 0o755 });
  const terminalEnv = {
    ...fixtureEnv,
    PATH: [cwd, fixtureEnv.PATH].join(delimiter),
    TEST_GUM_ARGS: argsPath,
    TEST_GUM_OUTPUT: 'policy\n',
  };
  const result = runInTerminal(cwd, terminalEnv, ['--dry-run']);
  assert.equal(result.status, 0, result.stderr || result.stdout);
  assert.match(result.stdout, /Would create commitlint\.config\.mjs/u);
  const gumArgs = JSON.parse((await readFile(argsPath, 'utf8')).trim());
  assert.ok(gumArgs.includes('--no-limit'));
  assert.ok(gumArgs.includes('--header'));
  await assert.rejects(access(join(cwd, config)), { code: 'ENOENT' });
});

test('treats interactive cancellation as no selected actions', async (t) => {
  const { cwd, env: fixtureEnv } = await fixture(t);
  const argsPath = join(cwd, 'gum-args');
  await writeFile(join(cwd, 'gum'), fakeGum, { mode: 0o755 });
  const terminalEnv = {
    ...fixtureEnv,
    PATH: [cwd, fixtureEnv.PATH].join(delimiter),
    TEST_GUM_ARGS: argsPath,
    TEST_GUM_STATUS: '130',
  };
  const result = runInTerminal(cwd, terminalEnv, ['--branch', 'trunk']);
  assert.equal(result.status, 0, result.stderr || result.stdout);
  assert.match(result.stdout, /No changes selected/u);
  await assert.rejects(access(join(cwd, config)), { code: 'ENOENT' });
});

test('replaces a clean tracked config only with permission and preserves the workflow in config-only mode', async (t) => {
  const { cwd, git, sync, read } = await fixture(t);
  await mkdir(join(cwd, '.github/workflows'), { recursive: true });
  await writeFile(join(cwd, workflow), 'custom workflow\n');
  await writeFile(join(cwd, config), 'old config\n');
  git('add', config);
  git('-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'old config');
  const blocked = sync('--config-only');
  assert.equal(blocked.status, 1);
  assert.match(blocked.stderr, /--replace/u);
  assert.equal(await read(config), 'old config\n');
  const replaced = sync('--config-only', '--replace');
  assert.equal(replaced.status, 0, replaced.stderr);
  assert.notEqual(await read(config), 'old config\n');
  assert.equal(await read(workflow), 'custom workflow\n');
  await writeFile(join(cwd, config), 'pending edits\n');
  const dirty = sync('--config-only', '--replace');
  assert.equal(dirty.status, 1);
  assert.match(dirty.stderr, /uncommitted/u);
  assert.equal(await read(config), 'pending edits\n');
});

for (const state of ['assume-unchanged', 'skip-worktree', 'deleted']) {
  test(`preserves a tracked config marked ${state}`, async (t) => {
    const { cwd, git, sync, read } = await fixture(t);
    await writeFile(join(cwd, config), 'old config\n');
    git('add', config);
    git('-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'old config');
    if (state === 'deleted') {
      await rm(join(cwd, config));
    } else {
      git('update-index', `--${state}`, config);
      await writeFile(join(cwd, config), 'pending edits\n');
    }

    const blocked = sync('--config-only', '--replace');
    assert.equal(blocked.status, 1, blocked.stderr);
    if (state === 'deleted') await assert.rejects(read(config), { code: 'ENOENT' });
    else assert.equal(await read(config), 'pending edits\n');
  });
}

test('refuses to stamp a config that a repository-local Commitlint override would hide', async (t) => {
  const { cwd, sync, read } = await fixture(t);
  const alternate = 'commitlint.config.cjs';
  await writeFile(join(cwd, alternate), 'module.exports = {};\n');
  const result = sync('--config-only');
  assert.equal(result.status, 1);
  assert.match(result.stderr, /commitlint\.config\.cjs/u);
  await assert.rejects(read(config), { code: 'ENOENT' });
});

test('refuses a symlinked workflow directory before stamping either file', async (t) => {
  const { cwd, sync, read } = await fixture(t);
  await symlink('.', join(cwd, '.github'));
  const result = sync('--branch', 'main');
  assert.equal(result.status, 1);
  assert.match(result.stderr, /symlink/u);
  await assert.rejects(read(config), { code: 'ENOENT' });
  await assert.rejects(read('workflows/commit-messages.yml'), { code: 'ENOENT' });
});
