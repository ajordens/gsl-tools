import { spawnSync } from 'node:child_process';
import { realpathSync } from 'node:fs';
import { isAbsolute, relative, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { ahead, checkout, dirty, verifyHistory } from './gsl-orca-git.mjs';

const [mode, ...args] = process.argv.slice(2);
const maxAge = 72 * 60 * 60 * 1000;
const timeout = 30_000;
const toolPath = fileURLToPath(import.meta.url);
const activeStates = new Set(['working', 'waiting', 'blocked']);
const executable = process.env.ORCA_CLI_COMMAND || (process.env.ORCA_DEV_REPO_ROOT ? 'orca-dev'
    : process.platform === 'linux' && !process.env.ORCA_TERMINAL_HANDLE ? 'orca-ide' : 'orca');

function inside(root, path) {
    const name = relative(root, path);
    return name !== '..' && !name.startsWith(`..${sep}`) && !isAbsolute(name);
}

function requireFact(condition, reason) {
    if (!condition) throw new Error(reason);
}

function orca(...args) {
    const result = spawnSync(executable, [...args, '--environment', 'local', '--json'], {
        encoding: 'utf8', timeout, maxBuffer: 16 * 1024 * 1024,
    });
    requireFact(result.status === 0, `Orca ${args.slice(0, 2).join(' ')} unavailable (${result.error?.code ?? `exit ${result.status}`})`);
    let response;
    try {
        response = JSON.parse(result.stdout);
    } catch {
        throw new Error(`invalid Orca ${args.slice(0, 2).join(' ')} response`);
    }
    const runtime = response?._meta?.runtimeId;
    requireFact(response?.ok === true && response.result && typeof runtime === 'string' && runtime.length > 0,
        'Orca response lacks a confirmed runtime');
    return { ...response.result, runtime };
}

function completeLocal(data) {
    return data.truncated === false && Array.isArray(data.hostScope?.hostIds) && data.hostScope.hostIds.includes('local') &&
        Array.isArray(data.hostScope?.omittedHostIds) && !data.hostScope.omittedHostIds.includes('local');
}

function inventory() {
    let data = orca('worktree', 'ps', '--agent-wait');
    if (data.truncated === true && Number.isSafeInteger(data.totalCount) && data.totalCount > 0) {
        data = orca('worktree', 'ps', '--agent-wait', '--limit', String(data.totalCount));
    }
    requireFact(completeLocal(data) && Array.isArray(data.worktrees) && data.totalCount === data.worktrees.length,
        'incomplete Orca workspace inventory for the local host');
    return data;
}

function physical(path) {
    try {
        return realpathSync(path);
    } catch {
        return null;
    }
}

function knownIdentity(data, row) {
    const host = row.address?.environment;
    const selector = row.address?.worktree;
    requireFact(host === 'local' && typeof selector === 'string' && selector.startsWith('identity:wt2:local:') &&
        typeof row.worktreeId === 'string' && typeof row.repoId === 'string', 'missing exact local Orca address');
    const result = orca('worktree', 'show', '--worktree', selector);
    const worktree = result.worktree;
    requireFact(result.runtime === data.runtime && worktree?.id === row.worktreeId && worktree.repoId === row.repoId &&
        worktree.hostId === 'local' && worktree.address?.worktree === selector && worktree.address?.environment === 'local' &&
        selector === `identity:${worktree.identity?.key}` && worktree.identity?.executionHostId === 'local' &&
        typeof worktree.instanceId === 'string' && worktree.instanceId !== '' && worktree.identity?.instanceId === worktree.instanceId &&
        worktree.path === row.path && worktree.isBare === false && worktree.isMainWorktree === false &&
        worktree.lastActivityAt === row.lastActivityAt, 'Orca registration is inconsistent or changed');
    return worktree;
}

function agentBusy(row) {
    requireFact(Array.isArray(row.agents), 'agent visibility is unknown');
    function busy(agent) {
        const states = [agent?.state];
        if (agent?.mainAgent != null) states.push(agent.mainAgent.state);
        const children = agent?.children ?? [];
        requireFact(Array.isArray(children) && states.every(state => state === 'done' || activeStates.has(state)),
            'agent status is missing or unknown');
        return children.map(busy).includes(true) || states.some(state => activeStates.has(state));
    }
    requireFact(row.agents.every(agent => Array.isArray(agent?.children)), 'agent child visibility is unknown');
    return row.agents.map(busy).includes(true);
}

function terminalBusy(row) {
    requireFact(Number.isSafeInteger(row.liveTerminalCount) && row.liveTerminalCount >= 0 &&
        row.unverifiableTerminalCount === 0 && row.terminalVerdict === (row.liveTerminalCount ? 'live' : 'none') &&
        typeof row.hasAttachedPty === 'boolean', 'terminal visibility is missing or unknown');
    return row.liveTerminalCount > 0 || row.hasAttachedPty;
}

function liveOccupancy(data, row) {
    const args = ['--worktree', row.address.worktree];
    const agents = orca('agent', 'list', ...args);
    requireFact(agents.runtime === data.runtime && completeLocal(agents) && Array.isArray(agents.agents),
        'scoped agent visibility is missing or unknown');
    const states = [];
    for (const agent of agents.agents) {
        requireFact(agent?.hostId === 'local' && agent.worktreeId === row.worktreeId, 'agent attribution is ambiguous');
        states.push(agent.state);
        if (agent.mainAgentState != null) states.push(agent.mainAgentState);
    }
    requireFact(states.every(state => state === 'done' || activeStates.has(state)), 'scoped agent status is missing or unknown');
    if (states.some(state => activeStates.has(state))) return 'working, waiting or blocked agent';
    const terminals = orca('terminal', 'list', ...args);
    requireFact(terminals.runtime === data.runtime && completeLocal(terminals) && Array.isArray(terminals.terminals) &&
        terminals.totalCount === terminals.terminals.length, 'scoped terminal visibility is missing or unknown');
    return terminals.terminals.length ? 'live terminal' : null;
}

function listening(data, row) {
    const started = Date.now();
    const result = orca('ports', '--worktree', row.address.worktree);
    requireFact(result.runtime === data.runtime && result.executionHostId === 'local' &&
        result.unavailableReason == null && Number.isSafeInteger(result.scannedAt) && result.scannedAt >= started &&
        result.scannedAt <= Date.now() && Array.isArray(result.ports), 'listening-port visibility is missing, stale or unknown');
    for (const port of result.ports) {
        requireFact(port?.kind === 'workspace' && port.owner?.worktreeId === row.worktreeId &&
            port.owner.repoId === row.repoId && port.owner.path === row.path && ['cwd', 'command'].includes(port.owner.confidence) &&
            Number.isInteger(port.port) && port.port > 0 && port.port <= 65535, 'listening-port attribution is ambiguous');
    }
    return result.ports.length > 0;
}

function snapshot(data, row, now) {
    requireFact(row.hostId === 'local' && row.workspaceKind === 'git' && row.isMainWorktree === false &&
        isAbsolute(row.path) && physical(row.path) === row.path, 'missing or noncanonical workspace path');
    const matches = data.worktrees.filter(other => other.hostId === 'local' &&
        (other.worktreeId === row.worktreeId || other.path === row.path ||
            (typeof other.path === 'string' && physical(other.path) === row.path)));
    requireFact(matches.length === 1, 'ambiguous Orca workspace registration');
    requireFact(Number.isSafeInteger(row.lastActivityAt) && row.lastActivityAt > 0 && row.lastActivityAt <= now,
        'last activity is missing or unknown');
    const agents = agentBusy(row);
    const terminals = terminalBusy(row);
    if (agents || terminals || now - row.lastActivityAt <= maxAge) {
        return { kept: agents ? 'working, waiting or blocked agent' : terminals ? 'live terminal' : 'last activity is not older than 72 hours' };
    }
    const registration = knownIdentity(data, row);
    const git = checkout(row.path);
    requireFact(Object.hasOwn(row, 'branch') && Object.hasOwn(registration, 'branch') && [row.branch, registration.branch].every(branch =>
        (branch === '' ? null : branch) === git.branch) && registration.head === git.tip, 'Orca and Git disagree on branch or tip');
    const occupied = liveOccupancy(data, row);
    if (occupied) return { kept: occupied };
    if (listening(data, row)) return { kept: 'workspace-attributed listening port' };
    return { row, git, instance: registration.instanceId, runtime: data.runtime };
}

function describe(path, ref) {
    const branch = ref === '' || ref === null ? '(detached)' : typeof ref === 'string' ? ref.replace(/^refs\/heads\//, '') : '(unknown)';
    return `${JSON.stringify(path)}  branch=${JSON.stringify(branch)}`;
}

function report(candidate) {
    const { git, row } = candidate;
    let dirtyState;
    try {
        dirtyState = dirty(git.path) ? 'yes' : 'no';
    } catch {
        dirtyState = 'unknown';
    }
    const pr = row.linkedPR?.state;
    const prState = ['open', 'closed', 'merged', 'draft'].includes(pr) ? pr : row.linkedPR === null ? 'not-linked' : 'unknown';
    const bot = row.bot || row.botHome ? 'yes' : row.bot === null && row.botHome === null ? 'no' : 'unknown';
    const botHome = row.botHome === null ? 'no' : row.botHome ? 'yes' : 'unknown';
    console.log(`Candidate: ${describe(git.path, git.branch)}  dirty=${dirtyState}  ahead-of-local-upstream=${ahead(git)}  linked-pr=${prState}  bot-associated=${bot}  bot-home=${botHome}`);
}

function gate([path, branch, tip, callerDir, scanDir, previous]) {
    requireFact(![callerDir, scanDir, toolPath].some(dir => inside(path, dir)),
        'contains the caller, scan directory, or running tool');
    const now = Date.now();
    const data = inventory();
    const rows = data.worktrees.filter(row => row?.hostId === 'local' && row.path === path);
    requireFact(rows.length === 1, 'exact Orca registration is missing or ambiguous');
    const current = snapshot(data, rows[0], now);
    requireFact(!current.kept, current.kept);
    requireFact(current.row.isActive === false && current.row.botHome === null,
        'active Orca workspace or protected bot home');
    requireFact(current.git.branch === (branch ? `refs/heads/${branch}` : null) && current.git.tip === tip,
        'Git branch or tip changed since preview');
    verifyHistory(path);
    const token = JSON.stringify({
        id: current.row.worktreeId, address: current.row.address.worktree, activity: current.row.lastActivityAt,
        instance: current.instance, runtime: current.runtime, git: current.git,
    });
    if (mode === 'snapshot') {
        console.log(token);
    } else {
        requireFact(previous === token, 'Orca registration, activity, path, branch or tip changed since preview');
    }
}

function reportDirectory(scanDir) {
    const now = Date.now();
    const data = inventory();
    let candidates = 0;
    for (const row of data.worktrees) {
        const path = row?.path;
        if (row?.workspaceKind === 'folder' || row?.isMainWorktree === true ||
            (typeof row?.hostId === 'string' && row.hostId !== 'local')) continue;
        if (typeof path !== 'string' || !isAbsolute(path)) {
            console.log('Unknown: Orca workspace has no absolute path');
            continue;
        }
        if (!inside(scanDir, path) && !inside(scanDir, physical(path) ?? path)) continue;
        const description = describe(path, row.branch);
        try {
            const result = snapshot(data, row, now);
            if (result.kept) console.log(`Not a candidate: ${description}: ${result.kept}`);
            else {
                report(result);
                candidates++;
            }
        } catch (error) {
            console.log(`Unknown: ${description}: ${error.message}`);
        }
    }
    console.log(`Orca candidates: ${candidates}. Native cleanup timers not consulted.`);
}

try {
    if (mode === 'report') reportDirectory(args[0]);
    else if (mode === 'snapshot' || mode === 'recheck') gate(args);
    else throw new Error('unrecognized Orca verification mode');
} catch (error) {
    console.error(mode === 'report' ? `Unknown: ${error.message}` : `Skip worktree ${JSON.stringify(args[0])}: ${error.message}.`);
    process.exitCode = 1;
}
