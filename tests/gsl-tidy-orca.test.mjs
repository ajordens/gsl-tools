import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const tidy = fileURLToPath(new URL('../bin/gsl-tidy', import.meta.url));
const now = 1_800_000_000_000;
const boundary = now - 72 * 60 * 60 * 1000;
const git = (cwd, ...args) => execFileSync('git', args, { cwd, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim();

// This program is executed through ORCA_CLI_COMMAND, never through the installed CLI.
const stub = String.raw`#!/usr/bin/env node
const fs = require('node:fs');
const { execFileSync } = require('node:child_process');
const { row, path, flow, unknown, ports, show, states } = JSON.parse(fs.readFileSync(process.env.ORCA_FIXTURE));
const args = process.argv.slice(2);
const action = args.slice(0, 2).join(' ');
const scope = { hostIds: ['local'], omittedHostIds: [] };
if (!args.includes('--json') || args[args.indexOf('--environment') + 1] !== 'local') process.exit(90);
const runtimeId = 'test-runtime';
let result;
let n = 0;
const count = process.env.ORCA_FIXTURE + '.count';
if (fs.existsSync(count)) n = Number(fs.readFileSync(count));
if (action === 'worktree ps') {
    fs.writeFileSync(count, String(++n));
    if (n === 2 && flow?.cmd) execFileSync('git', flow.cmd, { cwd: flow.cwd || path, stdio: 'ignore' });
    if (n === 2 && flow?.file) fs.writeFileSync(flow.file, 'changed');
    const worktrees = [{ ...row, ...(n > 1 ? flow?.row : null) }];
    if (unknown === 'registration') worktrees.push({ ...row, worktreeId: 'different' });
    result = { worktrees, truncated: unknown === 'inventory', totalCount: worktrees.length, hostScope: scope };
} else {
    if (args[args.indexOf('--worktree') + 1] !== (n > 1 ? flow?.row?.address : null)?.worktree &&
        args[args.indexOf('--worktree') + 1] !== row.address.worktree) process.exit(91);
    if (action === 'worktree show') {
        const current = { ...row, ...(n > 1 ? flow?.row : null) };
        const id = n > 1 && flow?.instance ? flow.instance : 'instance';
        const key = n > 1 && flow?.row?.address ? flow.row.address.worktree.slice('identity:'.length) : 'wt2:local:instance';
        result = { worktree: {
            id: current.worktreeId, identity: { key, executionHostId: 'local', instanceId: id },
            instanceId: id, hostId: 'local', repoId: row.repoId, address: current.address, path: current.path,
            branch: current.branch, head: n > 1 && flow?.tip ? flow.tip : show.head,
            isBare: false, isMainWorktree: false, lastActivityAt: current.lastActivityAt,
            ...show.extra, ...(n > 1 ? flow?.show : null),
        } };
    } else if (action === 'agent list') {
        result = { hostScope: scope, truncated: false,
            agents: (states || []).map(state => ({ hostId: 'local', worktreeId: row.worktreeId, state })) };
    } else if (action === 'terminal list') {
        const terminals = unknown === 'live-terminal-scoped' ? [{}] : [];
        result = { hostScope: scope, truncated: unknown === 'terminal-list', terminals, totalCount: terminals.length };
    } else if (args[0] === 'ports') {
        const owner = { path, repoId: row.repoId, worktreeId: row.worktreeId, confidence: 'cwd' };
        const listeners = ports ? [{ kind: 'workspace', owner, port: 8080 }] : [];
        if (ports === 'unknown') delete owner.confidence;
        result = { ports: listeners, scannedAt: Date.now(), executionHostId: 'local' };
        if (unknown === 'scan' || (n > 1 && flow?.portScanFails)) result.unavailableReason = 'port scan failed';
        if (unknown === 'stale-scan') result.scannedAt--;
    } else process.exit(92);
}
console.log(JSON.stringify({ ok: true, _meta: { runtimeId }, result }));
`;

function fixture(t, { detached = false, merged = true, fastForward = false, remoteTopic = false } = {}) {
    const root = mkdtempSync(join(realpathSync(tmpdir()), 'gsl-orca-tidy-'));
    t.after(() => rmSync(root, { recursive: true, force: true }));
    const repo = join(root, 'repo');
    const remote = join(root, 'remote.git');
    const workspace = join(root, 'work space\nwith newline');
    mkdirSync(repo);
    git(repo, 'init', '-b', 'main');
    git(repo, 'config', 'user.name', 'Fixture');
    git(repo, 'config', 'user.email', 'fixture@example.test');
    writeFileSync(join(repo, 'file'), 'base');
    git(repo, 'add', 'file');
    git(repo, 'commit', '-m', 'base');
    git(repo, 'init', '--bare', '-b', 'main', remote);
    git(repo, 'remote', 'add', 'origin', remote);
    git(repo, 'push', '-u', 'origin', 'main');
    git(repo, 'worktree', 'add', '-b', 'topic', workspace);
    git(workspace, 'branch', '--set-upstream-to=origin/main');
    writeFileSync(join(workspace, 'file'), 'feature');
    git(workspace, 'commit', '-am', 'feature');
    const tip = git(workspace, 'rev-parse', 'HEAD');
    if (remoteTopic) git(repo, 'push', 'origin', 'topic');
    if (merged) {
        git(repo, 'merge', fastForward ? '--ff-only' : '--no-ff', 'topic', '-m', 'merge');
        git(repo, 'push', 'origin', 'main');
    }
    if (detached) git(workspace, 'checkout', '--detach');
    const path = join(root, 'fixture.json');
    const executable = join(root, 'orca-stub');
    const clock = join(root, 'clock.cjs');
    writeFileSync(executable, stub, { mode: 0o755 });
    writeFileSync(clock, `Date.now = () => ${now};\n`);
    const row = {
        path: workspace, branch: detached ? null : 'refs/heads/topic', worktreeId: `repo::${workspace}`,
        repoId: 'repo', hostId: 'local', workspaceKind: 'git', isMainWorktree: false,
        address: { environment: 'local', worktree: 'identity:wt2:local:instance' },
        isActive: false, lastActivityAt: boundary - 1, agents: [], liveTerminalCount: 0, unverifiableTerminalCount: 0,
        terminalVerdict: 'none', hasAttachedPty: false, bot: null, botHome: null, linkedPR: null,
    };
    return {
        root, repo, remote, workspace, tip,
        run(mode, options = {}) {
            const { args = [], env = {}, ...config } = options;
            writeFileSync(path, JSON.stringify({ ...config, path: workspace, row: { ...row, ...config.row }, show: { head: tip, ...config.show } }));
            rmSync(`${path}.count`, { force: true });
            const run = spawnSync(tidy, [...(mode ? [mode] : []), '--cwd', root, ...args], {
                cwd: root, encoding: 'utf8', env: { ...process.env, ...env, ORCA_CLI_COMMAND: executable,
                    ORCA_FIXTURE: path, NODE_OPTIONS: `--require=${clock}` },
            });
            assert.equal(run.signal, null, run.stderr);
            return { ...run, output: run.stdout + run.stderr };
        },
        registered() { return git(repo, 'worktree', 'list', '--porcelain', '-z').includes(`worktree ${workspace}\0`); },
        branch() { return git(repo, 'for-each-ref', '--format=%(objectname)', 'refs/heads/topic'); },
    };
}

const report = '--candidates';
const clean = '--auto-cleanup';
const agent = state => ({ agents: [{ state, children: [] }] });

test('strict candidate age, occupancy, and unverifiable signals', t => {
    const f = fixture(t);
    const cases = [
        [{}, /^Candidate: .*branch="topic"/m],
        [{ row: { lastActivityAt: boundary } }, /Not a candidate: .*72 hours/],
        [{ row: { lastActivityAt: boundary + 1 } }, /Not a candidate: .*72 hours/],
        [{ row: { lastActivityAt: 0 } }, /Unknown: .*activity/],
        [{ row: { lastActivityAt: now + 1 } }, /Unknown: .*activity/],
        ...['working', 'waiting', 'blocked'].map(state => [{ row: agent(state) }, /Not a candidate: .*agent/]),
        [{ row: agent('unknown') }, /Unknown: .*agent/],
        [{ row: { agents: null } }, /Unknown: .*agent/],
        [{ row: { agents: [{ state: 'done', children: [{ state: 'waiting' }] }] } }, /Not a candidate: .*agent/],
        [{ states: ['waiting'] }, /Not a candidate: .*agent/],
        [{ states: [null] }, /Unknown: .*agent/],
        [{ row: { terminalVerdict: 'live', liveTerminalCount: 1 } }, /Not a candidate: .*live terminal/],
        [{ row: { terminalVerdict: null, unverifiableTerminalCount: 1 } }, /Unknown: .*terminal/],
        [{ unknown: 'live-terminal-scoped' }, /Not a candidate: .*live terminal/],
        [{ unknown: 'terminal-list' }, /Unknown: .*terminal/],
        [{ ports: true }, /Not a candidate: .*listening port/],
        [{ ports: 'unknown' }, /Unknown: .*attribution/],
        [{ unknown: 'scan' }, /Unknown: .*listening-port/],
        [{ unknown: 'stale-scan' }, /Unknown: .*listening-port/],
        [{ unknown: 'registration' }, /Unknown: .*ambiguous Orca/],
        [{ unknown: 'inventory' }, /Unknown: .*incomplete Orca/],
        [{ show: { head: 'f'.repeat(40) } }, /Unknown: .*disagree/],
    ];
    for (const [options, expected] of cases) {
        const { output } = f.run(report, options);
        assert.match(output, expected, JSON.stringify(options));
        if (Object.keys(options).length) assert.doesNotMatch(output, /^Candidate:/m);
    }
    assert(f.registered());
});

test('report gives path and branch with dirty, unpushed, open PR and bot state without Git writes', t => {
    const f = fixture(t, { merged: false });
    const gitDir = git(f.workspace, 'rev-parse', '--absolute-git-dir');
    const index = readFileSync(join(gitDir, 'index'));
    const refs = git(f.repo, 'show-ref');
    const remoteRefs = git(f.remote, 'show-ref');
    const worktrees = git(f.repo, 'worktree', 'list', '--porcelain', '-z');
    const fetchHead = join(f.repo, '.git', 'FETCH_HEAD');
    writeFileSync(fetchHead, 'original fetch state\n');
    const originalFetchHead = readFileSync(fetchHead);
    git(f.repo, 'update-ref', 'refs/remotes/origin/should-not-prune', f.tip);
    writeFileSync(join(f.workspace, 'untracked'), 'user work');
    const run = f.run(report, { row: { linkedPR: { state: 'open' }, bot: { protected: true } } });
    assert.equal(run.status, 0, run.output);
    assert(run.stdout.includes(JSON.stringify(f.workspace)));
    assert.match(run.stdout, /branch="topic"  dirty=yes  ahead-of-local-upstream=yes  linked-pr=open  bot-associated=yes/);
    assert.deepEqual(readFileSync(join(gitDir, 'index')), index);
    assert.equal(git(f.repo, 'show-ref').replace(/^.* refs\/remotes\/origin\/should-not-prune\n?/m, '').trim(), refs);
    assert.deepEqual(readFileSync(fetchHead), originalFetchHead);
    assert.equal(git(f.remote, 'show-ref'), remoteRefs);
    assert.equal(git(f.repo, 'worktree', 'list', '--porcelain', '-z'), worktrees);
    assert.equal(readFileSync(join(f.workspace, 'untracked'), 'utf8'), 'user work');
});

test('auto-cleanup gates merged worktree removal without dropping normal fetch or remote cleanup', t => {
    const f = fixture(t, { remoteTopic: true });
    const run = f.run(clean);
    assert.equal(run.status, 0, run.output);
    assert.match(run.output, /Merged worktree:/);
    assert(!f.registered());
    assert(!existsSync(f.workspace));
    assert.equal(f.branch(), '');
    assert.equal(git(f.remote, 'for-each-ref', 'refs/heads/topic'), '');
    assert(existsSync(join(f.repo, '.git', 'FETCH_HEAD')));
});

test('auto-cleanup without verifiable Orca activity keeps worktrees and their branches', t => {
    const f = fixture(t, { remoteTopic: true });
    const run = f.run(clean, { unknown: 'inventory' });
    assert.match(run.output, /Skip worktree .*incomplete Orca workspace inventory/);
    assert(f.registered());
    assert.equal(f.branch(), f.tip);
    assert.equal(git(f.remote, 'rev-parse', 'refs/heads/topic'), f.tip);
    assert(existsSync(join(f.repo, '.git', 'FETCH_HEAD')));
});

test('cleanup keeps work changed after preview or with unverified merge evidence', async t => {
    const cases = [
        ['already dirty', f => { writeFileSync(join(f.workspace, 'untracked'), 'user work'); return {}; }, /uncommitted changes/],
        ['dirty-while-looking', f => ({ flow: { file: join(f.workspace, 'new-file') } }), /uncommitted changes/],
        ['locked', f => ({ flow: { cwd: f.repo, cmd: ['worktree', 'lock', f.workspace] } }), /changed|locked/],
        ['recovering', f => ({ flow: { file: join(git(f.workspace, 'rev-parse', '--absolute-git-dir'), 'gsl-rebase-stash-dirty.lock') } }), /recovery/],
        ['working', () => ({ flow: { row: agent('working') } }), /working.*agent/],
        ['port scan became unavailable', () => ({ flow: { portScanFails: true } }), /listening-port visibility/],
        ['activity', () => ({ flow: { row: { lastActivityAt: boundary - 20 } } }), /changed since preview/],
        ['Orca address', () => ({ flow: { row: { address: { environment: 'local', worktree: 'identity:wt2:local:other' } }, instance: 'other' } }), /changed since preview/],
        ['Orca ID', () => ({ flow: { row: { worktreeId: 'new-registration' } } }), /registration.*changed/],
        ['Orca path', f => ({ flow: { show: { path: f.repo } } }), /registration is inconsistent/],
        ['Git moved', f => ({ flow: { cwd: f.repo, cmd: ['worktree', 'move', f.workspace, join(f.root, 'moved')] } }), /workspace path/],
        ['Orca branch', () => ({ flow: { show: { branch: 'refs/heads/different' } } }), /disagree/],
        ['Git branch', () => ({ flow: { cmd: ['checkout', '--detach'], row: { branch: null } } }), /changed since preview/],
        ['Git tip', f => ({ flow: { cmd: ['reset', '--hard', 'HEAD^'], tip: git(f.workspace, 'rev-parse', 'HEAD^') } }), /changed since preview/],
        ['merge base changed', f => ({ flow: { cwd: f.remote, cmd: ['update-ref', 'refs/heads/main', `${f.tip}^`] } }), /could not reconfirm merge evidence/],
        ['no merge', () => ({}), /no verified merge evidence/, { merged: false }],
        ['fast-forward or fresh branch', () => ({}), /no commits of its own/, { fastForward: true }],
        ['remote unavailable', f => { rmSync(f.remote, { recursive: true }); return {}; }, /does not appear to be a git repository/],
    ];
    for (const [name, options, reason, settings] of cases) {
        await t.test(name, part => {
            const f = fixture(part, settings);
            const run = f.run(clean, options(f));
            assert.match(run.output, reason, run.output);
            assert.doesNotMatch(run.output, /Deleted local branch/);
            assert(existsSync(name === 'Git moved' ? join(f.root, 'moved') : f.workspace));
            assert.equal(f.branch(), name === 'Git tip' ? git(f.workspace, 'rev-parse', 'HEAD') : f.tip);
        });
    }
});

test('attached branch in another worktree is preserved', t => {
    const f = fixture(t);
    const other = join(f.root, 'other');
    git(f.repo, 'worktree', 'add', '--force', other, 'topic');
    const run = f.run(clean);
    assert.match(run.output, /Merged worktree:/);
    assert(!f.registered());
    assert.equal(git(other, 'symbolic-ref', 'HEAD'), 'refs/heads/topic');
    assert.equal(f.branch(), f.tip);
});

test('detached checkout is reported and removed separately from attached checkouts', t => {
    const f = fixture(t, { detached: true });
    git(f.repo, 'worktree', 'add', join(f.root, 'attached'), 'topic');
    assert.match(f.run(report).output, /Candidate: .*branch="\(detached\)"/);
    const run = f.run(clean);
    assert.match(run.output, /Merged worktree: [\s\S]*\(detached HEAD, Git ancestry\)/);
    assert(!f.registered());
    assert.equal(f.branch(), f.tip);
});

test('detached unmerged tip is retained even when it has no local branch', t => {
    const f = fixture(t, { detached: true, merged: false });
    git(f.repo, 'branch', '-D', 'topic');
    const run = f.run(clean);
    assert.doesNotMatch(run.output, /Merged worktree:/);
    assert(f.registered());
    assert.equal(git(f.workspace, 'rev-parse', 'HEAD'), f.tip);
});

test('interrupting a deletion prompt stops tidy, including delegated branch cleanup', async t => {
    for (const target of ['worktree', 'branch']) {
        await t.test(target, t => {
            const f = fixture(t);
            if (target === 'branch') git(f.repo, 'worktree', 'remove', f.workspace);
            git(f.repo, 'branch', 'z-later', 'main');
            const prompts = join(f.root, 'prompts');
            const scratch = join(f.root, 'tmp');
            mkdirSync(scratch);
            writeFileSync(join(f.root, 'gum'), '#!/bin/sh\nprintf \'%s\\n\' "$*" >> "$GSL_TEST_PROMPTS"\nexit 130\n', { mode: 0o755 });
            const args = process.platform === 'darwin'
                ? ['-q', '/dev/null', tidy, '--cwd', f.root]
                : ['-q', '-e', '-c', 'exec "$GSL_TEST_TIDY" --cwd "$GSL_TEST_ROOT"', '/dev/null'];
            const run = spawnSync('script', args, {
                cwd: f.root, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], timeout: 20_000,
                env: { ...process.env, PATH: `${f.root}:${process.env.PATH}`, GSL_TEST_PROMPTS: prompts,
                    GSL_TEST_TIDY: tidy, GSL_TEST_ROOT: f.root, SHELL: '/bin/sh', TMPDIR: scratch },
            });
            assert.ifError(run.error);
            assert.equal(run.status, 130, run.stdout + run.stderr);
            const prompt = readFileSync(prompts, 'utf8');
            assert.ok(prompt.startsWith(`confirm --default=false Delete ${target === 'branch' ? 'local branch' : 'worktree'} `), prompt);
            assert.doesNotMatch(prompt, /z-later/u);
            assert.equal(f.registered(), target === 'worktree');
            assert.equal(f.branch(), f.tip);
            assert.deepEqual(readdirSync(scratch), []);
        });
    }
});

test('default dry run still fetches and does not consult Orca; modes cannot compose', t => {
    const f = fixture(t, { merged: false });
    assert.equal(f.run(report, { args: ['--dry-run'] }).status, 2);
    assert.equal(f.run(report, { args: [clean] }).status, 2);
    assert.equal(f.run('--orca-candidates').status, 2);
    assert.equal(f.run('--orca-auto-cleanup').status, 2);
    assert(!existsSync(join(f.repo, '.git', 'FETCH_HEAD')));
    // Place the disposable bare remote outside the directory the legacy mode scans.
    const run = spawnSync(tidy, ['--cwd', f.repo, '--dry-run'], {
        env: { ...process.env, ORCA_CLI_COMMAND: '/no-such-orca' }, encoding: 'utf8',
    });
    assert.equal(run.status, 0, run.stdout + run.stderr);
    assert(existsSync(join(f.repo, '.git', 'FETCH_HEAD')));
    assert(f.registered());
    assert.equal(f.branch(), f.tip);
});
