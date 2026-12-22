import assert from 'node:assert/strict';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const projectRoot = fileURLToPath(new URL('../', import.meta.url));
const commitlint = join(projectRoot, 'node_modules', '.bin', 'commitlint');

test('Commitlint enforces the shared commit-message policy', async (t) => {
  const directory = await mkdtemp(join(tmpdir(), 'gsl-commit-policy-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  let sequence = 0;

  async function lint(message) {
    const messagePath = join(directory, `message-${sequence++}.txt`);
    await writeFile(messagePath, message);
    return spawnSync(commitlint, ['--edit', messagePath], {
      cwd: projectRoot,
      encoding: 'utf8',
    });
  }

  const valid = await lint('feat: add policy coverage\n\nAdd a focused test.\n');
  assert.equal(valid.status, 0, `${valid.stdout}\n${valid.stderr}`);

  const invalidSubject = await lint('feature: add policy coverage\n');
  assert.notEqual(invalidSubject.status, 0, `${invalidSubject.stdout}\n${invalidSubject.stderr}`);

  const line119 = await lint(`fix: check line boundaries\n\n${'x'.repeat(119)}\n`);
  assert.equal(line119.status, 0, `${line119.stdout}\n${line119.stderr}`);

  const line120 = await lint(`fix: check line boundaries\n\n${'x'.repeat(120)}\n`);
  assert.notEqual(line120.status, 0, `${line120.stdout}\n${line120.stderr}`);

  const dependabotMessage = [
    'build: bump eslint from 10.16.0 to 10.17.0 (#12)',
    '',
    'Signed-off-by: dependabot[bot] <support@github.com>',
    'Co-authored-by: dependabot[bot] <49699333+dependabot[bot]@users.noreply.github.com>',
    '',
  ].join('\n');
  const dependabot = await lint(dependabotMessage);
  assert.equal(dependabot.status, 0, `${dependabot.stdout}\n${dependabot.stderr}`);

  for (const prefix of ['feat: check trailers\n\n', dependabotMessage]) {
    const coAuthor = await lint(`${prefix}Co-aUtHoReD-bY: Test <test@example.invalid>\n`);
    assert.notEqual(coAuthor.status, 0, `${coAuthor.stdout}\n${coAuthor.stderr}`);
  }
});
