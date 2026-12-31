#!/usr/bin/env node

const { execFileSync } = require('node:child_process');

const repo = process.env.GSL_ORCA_TEST_REPO;
if (!repo) process.exit(2);
const args = process.argv.slice(2);
const selector = args[args.indexOf('--worktree') + 1];
const listing = execFileSync(process.env.GSL_REAL_GIT || 'git', ['-C', repo, 'worktree', 'list', '--porcelain', '-z'], { encoding: 'utf8' });
const worktrees = listing.split('\0\0').filter(Boolean).slice(1).map(record => {
    const [entry, head, branch] = record.split('\0');
    const path = entry.slice('worktree '.length);
    const instanceId = Buffer.from(path).toString('base64url');
    const key = `wt2:local:${instanceId}`;
    const id = `test-repo::${path}`;
    return { id, worktreeId: id, path, head: head.slice('HEAD '.length), branch: branch === 'detached' ? null : branch.slice('branch '.length),
        repoId: 'test-repo', hostId: 'local', workspaceKind: 'git', isMainWorktree: false, isBare: false,
        instanceId, identity: { key, instanceId, executionHostId: 'local' }, address: { environment: 'local', worktree: `identity:${key}` },
        lastActivityAt: 1, isActive: false, botHome: null, agents: [], terminalVerdict: 'none', liveTerminalCount: 0,
        unverifiableTerminalCount: 0, hasAttachedPty: false };
});
const hostScope = { hostIds: ['local'], omittedHostIds: [] };
const selected = worktrees.find(worktree => worktree.address.worktree === selector);
let result;
switch (args.slice(0, 2).join(' ')) {
    case 'worktree ps': result = { worktrees, hostScope, totalCount: worktrees.length, truncated: false }; break;
    case 'worktree show': result = { worktree: selected }; break;
    case 'agent list': result = { agents: [], hostScope, truncated: false }; break;
    case 'terminal list': result = { terminals: [], hostScope, totalCount: 0, truncated: false }; break;
    default:
        if (args[0] !== 'ports') process.exit(2);
        result = { ports: [], executionHostId: 'local', scannedAt: Date.now() };
}
if (args[0] !== 'worktree' || args[1] !== 'ps') {
    if (!selected) process.exit(2);
}
console.log(JSON.stringify({ ok: true, result, _meta: { runtimeId: 'test-runtime' } }));
