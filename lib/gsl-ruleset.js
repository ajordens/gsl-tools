const { execFileSync } = require('node:child_process');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { isDeepStrictEqual } = require('node:util');

const templatePath = join(__dirname, '../templates/commit-messages-ruleset.json');
const workflowPath = 'actions/workflows/commit-messages.yml';
const weekInMilliseconds = 7 * 24 * 60 * 60 * 1000;

function githubSlug(origin) {
  const match = /^(?:https:\/\/github\.com\/|ssh:\/\/git@github\.com\/|git@github\.com:)([a-z0-9-]+)\/([a-z0-9_.-]+?)(?:\.git)?\/?$/iu.exec(origin);
  if (!match || match[2] === '.' || match[2] === '..') {
    throw new Error('Ruleset activation requires a GitHub.com origin URL.');
  }
  return `${match[1]}/${match[2]}`;
}

function githubApi(path, { method = 'GET', body, paginate = false } = {}) {
  const args = ['api', path, '--hostname', 'github.com', '--method', method];
  if (paginate) args.push('--paginate', '--slurp');
  if (body) args.push('--input', '-');
  return JSON.parse(execFileSync('gh', args, {
    encoding: 'utf8',
    env: { ...process.env, GH_PROMPT_DISABLED: '1', GH_DEBUG: '' },
    input: body && JSON.stringify(body),
    stdio: ['pipe', 'pipe', 'pipe'],
  }));
}

function definition({ name, target, bypass_actors, conditions, rules }) {
  return {
    name, target, bypass_actors, conditions,
    rules: rules?.map((rule) => {
      if (rule.type !== 'required_status_checks' || rule.parameters?.do_not_enforce_on_create !== false) return rule;
      const { do_not_enforce_on_create, ...parameters } = rule.parameters;
      return { ...rule, parameters };
    }),
  };
}

function verifyPassingCheck(path, repo, check) {
  if (githubApi(`${path}/${workflowPath}`).state !== 'active') {
    throw new Error(`The commit-message workflow is not active on ${repo.full_name}.`);
  }
  const cutoff = Date.now() - weekInMilliseconds;
  const query = new URLSearchParams({
    event: 'pull_request', status: 'success', created: `>=${new Date(cutoff).toISOString()}`, per_page: '100',
  });
  const pages = githubApi(`${path}/${workflowPath}/runs?${query}`, { paginate: true });
  for (const run of pages.flatMap((page) => page.workflow_runs)) {
    if (!/^[a-f0-9]{40}$/u.test(run.head_sha) || !Number.isSafeInteger(run.check_suite_id)) continue;
    if (run.pull_requests?.length !== 1) continue;
    const [pr] = run.pull_requests;
    if (pr.head?.sha !== run.head_sha || pr.base?.ref !== repo.default_branch || pr.base?.repo?.id !== repo.id) continue;
    const { check_runs: checks } = githubApi(
      `${path}/check-suites/${run.check_suite_id}/check-runs?check_name=${encodeURIComponent(check.context)}`,
    );
    if (checks.some((candidate) => candidate.name === check.context && candidate.app?.id === check.integration_id &&
      candidate.conclusion === 'success' && Date.parse(candidate.completed_at) >= cutoff)) return;
  }
  throw new Error(`No recent successful GitHub Actions ${check.context} check on a PR to ${repo.full_name}:${repo.default_branch}.`);
}

function isActiveRuleset(path, name, template) {
  const current = githubApi(path);
  if (!isDeepStrictEqual(definition(current), definition(template))) {
    throw new Error(`The ${template.name} ruleset on ${name} differs from the template; review it manually.`);
  }
  if (current.enforcement !== 'disabled' && current.enforcement !== 'active') {
    throw new Error(`The ${template.name} ruleset uses ${current.enforcement} enforcement; review it manually.`);
  }
  return current.enforcement === 'active';
}

function enableRuleset(origins, { dryRun }) {
  const [slug, ...otherSlugs] = origins.map(githubSlug);
  if (otherSlugs.some((other) => other.toLowerCase() !== slug.toLowerCase())) {
    throw new Error('Origin fetch and push URLs must identify the same GitHub repository.');
  }
  const path = `repos/${slug}`;
  const repo = githubApi(path);
  if (!Number.isSafeInteger(repo.id) || repo.full_name?.toLowerCase() !== slug.toLowerCase()) {
    throw new Error(`Origin no longer identifies ${slug}.`);
  }
  if (repo.archived) throw new Error(`Cannot activate a ruleset on archived repository ${repo.full_name}.`);
  if (!repo.permissions?.admin) throw new Error(`Activating a ruleset requires admin access to ${repo.full_name}.`);

  const template = JSON.parse(readFileSync(templatePath, 'utf8'));
  const rulesets = githubApi(`${path}/rulesets?includes_parents=true&per_page=100`, { paginate: true }).flat();
  const matches = rulesets.filter((rule) => rule.name.toLowerCase() === template.name.toLowerCase());
  if (matches.length > 1) throw new Error(`More than one ruleset is named ${template.name} on ${repo.full_name}.`);
  const [match] = matches;
  const rulePath = `${path}/rulesets${match ? `/${match.id}` : ''}`;
  const reportActive = () => {
    console.log(`The ${template.name} ruleset is already active: https://github.com/${repo.full_name}/rules/${match.id}`);
  };
  if (match) {
    if (match.source_type !== 'Repository' || match.source?.toLowerCase() !== repo.full_name.toLowerCase()) {
      throw new Error(`The ${template.name} ruleset is inherited; manage it at its source.`);
    }
    if (isActiveRuleset(rulePath, repo.full_name, template)) {
      reportActive();
      return;
    }
  }

  verifyPassingCheck(path, repo, template.rules[0].parameters.required_status_checks[0]);
  if (dryRun) {
    console.log(`Would ${match ? 'activate' : 'create and activate'} the ${template.name} ruleset on ${repo.full_name}.`);
    return;
  }
  if (match && isActiveRuleset(rulePath, repo.full_name, template)) {
    reportActive();
    return;
  }
  const updated = githubApi(rulePath, {
    method: match ? 'PUT' : 'POST',
    body: { ...(match ? {} : template), enforcement: 'active' },
  });
  if (updated.enforcement !== 'active' || !isDeepStrictEqual(definition(updated), definition(template))) {
    throw new Error(`GitHub returned an unexpected ruleset after the update; check ${repo.full_name} settings.`);
  }
  console.log(`Active ${template.name} ruleset: https://github.com/${repo.full_name}/rules/${updated.id}`);
}

module.exports = { enableRuleset };
