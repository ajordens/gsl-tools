import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { constants } from 'node:fs';
import { access, mkdir, mkdtemp, readFile, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('../bin/gsl-sync-commit-policy', import.meta.url));
const config = 'commitlint.config.mjs';
const workflow = '.github/workflows/commit-messages.yml';
const env = { ...process.env, GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1' };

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
  return {
    cwd,
    git,
    sync: (...args) => spawnSync(process.execPath, [cli, '--cwd', cwd, ...args], { env, encoding: 'utf8' }),
    read: (file) => readFile(join(cwd, file), 'utf8'),
  };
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
  const result = sync('--branch', 'release/next+stable', '--install-hook');
  assert.equal(result.status, 0, result.stderr);
  const installed = await read(workflow);
  assert.match(installed, /branches: \["release\/next\\\\\+stable"\]/u);
  assert.match(installed, /corepack prepare pnpm@12\.26\.0 --activate/u);
  assert.match(installed, /pnpm install --frozen-lockfile --ignore-scripts --filter @gsl\/example/u);
  assert.match(installed, /pnpm run test:commits/u);
  assert.match(installed, /pnpm run lint:commits "/u);
  await access(join(cwd, '.git/hooks/commit-msg'), constants.X_OK);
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
