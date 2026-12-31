import { spawnSync } from 'node:child_process';
import { lstatSync, realpathSync, statSync } from 'node:fs';
import { join } from 'node:path';

const env = {
    ...process.env,
    GIT_OPTIONAL_LOCKS: '0',
    GIT_NO_LAZY_FETCH: '1',
    GIT_NO_REPLACE_OBJECTS: '1',
    GIT_TERMINAL_PROMPT: '0',
    GIT_ALLOW_PROTOCOL: '',
};
const oid = /^[0-9a-f]{40}(?:[0-9a-f]{24})?$/;
const headPrefix = 'refs/heads/';

function git(path, ...args) {
    return spawnSync('git', ['-C', path, '-c', 'core.fsmonitor=false', '-c', 'core.hooksPath=/dev/null', ...args], {
        encoding: 'utf8', env, timeout: 30_000, maxBuffer: 16 * 1024 * 1024,
    });
}

function readGit(path, ...args) {
    const result = git(path, ...args);
    if (result.status !== 0 || result.stderr || result.stdout.includes('\ufffd')) {
        throw new Error(`could not verify git ${args[0]}`);
    }
    return result.stdout.replace(/\n$/, '');
}

function fileIdentity(path) {
    const { dev, ino } = statSync(path, { bigint: true });
    return `${dev}:${ino}`;
}

function worktrees(path) {
    const listing = readGit(path, 'worktree', 'list', '--porcelain', '-z');
    if (!listing.endsWith('\0\0')) throw new Error('incomplete Git worktree inventory');
    return listing.slice(0, -2).split('\0\0').map(record => {
        const [line, ...fields] = record.split('\0');
        if (!line.startsWith('worktree /') || fields.some(field => !/^(HEAD |branch refs\/heads\/|detached$|bare$|locked(?: |$)|prunable(?: |$))/.test(field))) {
            throw new Error('unrecognized Git worktree registration');
        }
        const tips = fields.filter(field => field.startsWith('HEAD '));
        const heads = fields.filter(field => field === 'detached' || field.startsWith(`branch ${headPrefix}`));
        const bare = fields.includes('bare');
        if (!bare && (tips.length !== 1 || !oid.test(tips[0].slice(5)) || heads.length !== 1)) {
            throw new Error('ambiguous Git worktree registration');
        }
        return {
            path: line.slice(9), tip: tips[0]?.slice(5),
            branch: heads[0]?.startsWith('branch ') ? heads[0].slice(7) : null,
            bare, locked: fields.some(field => /^(locked|prunable)( |$)/.test(field)),
        };
    });
}

export function checkout(path) {
    if (realpathSync(path) !== path || readGit(path, 'rev-parse', '--show-toplevel') !== path || !lstatSync(join(path, '.git')).isFile()) {
        throw new Error('not the physical path of a linked Git checkout');
    }
    const inventory = worktrees(path);
    const matches = inventory.filter(row => row.path === path);
    if (matches.length !== 1 || inventory[0].path === path) throw new Error('not one noncanonical Git registration');
    const entry = matches[0];
    const gitDir = realpathSync(readGit(path, 'rev-parse', '--absolute-git-dir'));
    const common = realpathSync(readGit(path, 'rev-parse', '--path-format=absolute', '--git-common-dir'));
    const head = git(path, 'symbolic-ref', '--quiet', '--no-recurse', 'HEAD');
    const branch = head.status === 1 && !head.stderr ? null : head.stdout?.replace(/\n$/, '');
    const symbolicBranch = branch && git(path, 'symbolic-ref', '--quiet', branch);
    if ((head.status !== 0 && head.status !== 1) || head.stderr || branch !== entry.branch ||
        (symbolicBranch && (symbolicBranch.status !== 1 || symbolicBranch.stderr)) ||
        readGit(path, 'rev-parse', '--verify', 'HEAD') !== entry.tip || realpathSync(inventory[0].path) !== inventory[0].path) {
        throw new Error('Git branch, tip or primary checkout is unverified');
    }
    return { ...entry, gitDir, common, primary: inventory[0].path, directoryId: fileIdentity(path), gitDirId: fileIdentity(gitDir) };
}

function requireFullObjects(path) {
    const promisor = git(path, 'config', '--get-regexp', '^(extensions\\.partialclone|remote\\..*\\.promisor)$');
    if (promisor.status !== 1 || promisor.stderr) throw new Error('partial clone or object visibility is unverified');
}

export function verifyHistory(path) {
    requireFullObjects(path);
    if (readGit(path, 'rev-parse', '--is-shallow-repository') !== 'false' || process.env.GIT_GRAFT_FILE) {
        throw new Error('complete Git history is unverified');
    }
    const grafts = readGit(path, 'rev-parse', '--path-format=absolute', '--git-path', 'info/grafts');
    try {
        lstatSync(grafts);
        throw new Error('Git grafts can change merge evidence');
    } catch (error) {
        if (error.code !== 'ENOENT') throw error;
    }
}

export function dirty(path) {
    requireFullObjects(path);
    const flags = readGit(path, 'ls-files', '-v', '-z').split('\0');
    if (flags.some(entry => /^[a-zS] /.test(entry))) throw new Error('index entries can hide edits');
    return readGit(path, 'status', '--porcelain', '-z', '--untracked-files=normal', '--ignore-submodules=none') !== '';
}

export function ahead({ path, branch }) {
    if (!branch) return 'not-applicable';
    try {
        requireFullObjects(path);
        const upstream = readGit(path, 'rev-parse', '--verify', '@{upstream}^{commit}');
        if (oid.test(upstream)) {
            const count = readGit(path, 'rev-list', '--count', `${upstream}..HEAD`);
            if (/^\d+$/.test(count)) return count === '0' ? 'no' : 'yes';
        }
    } catch {
        return 'unknown';
    }
    return 'unknown';
}
