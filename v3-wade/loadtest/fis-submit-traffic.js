import http from 'k6/http';
import { check } from 'k6';
import { SharedArray } from 'k6/data';
import exec from 'k6/execution';
import { Counter } from 'k6/metrics';

function integerOption(name, fallback, minimum = 1) {
  const value = Number(__ENV[name] || fallback);
  if (!Number.isSafeInteger(value) || value < minimum) {
    throw new Error(`${name} must be an integer of at least ${minimum}`);
  }
  return value;
}

function isId(value) {
  return Number.isSafeInteger(value) && value > 0;
}

function isToken(value) {
  return typeof value === 'string' && /^[A-Za-z0-9_.-]+$/.test(value);
}

function isSource(value) {
  return typeof value === 'string' && !!value.trim();
}

const baseUrl = __ENV.BASE_URL || 'https://wade.cosmoscode.site';
const testId = __ENV.TEST_ID;
const rate = integerOption('RATE', 1);
const durationSeconds = integerOption('DURATION_SECONDS', 60);
const vus = integerOption('PREALLOCATED_VUS', rate * 2);
const maxVus = integerOption('MAX_VUS', vus);
const fixtureOffset = integerOption('FIXTURE_OFFSET', 0, 0);
const requiredFixtures = rate * durationSeconds;
const endOffset = fixtureOffset + requiredFixtures;
const attempted = new Counter('wade_submission_attempted');
const outcomes = new Counter('wade_submission_outcomes');

if (baseUrl !== 'https://wade.cosmoscode.site' && !/^http:\/\/127\.0\.0\.1:\d+$/.test(baseUrl)) {
  throw new Error('Use the Wade training origin or a loopback mock');
}
if (!testId || !/^[A-Za-z0-9_.-]+$/.test(testId) || maxVus < vus) {
  throw new Error('Set a valid TEST_ID and keep MAX_VUS at or above PREALLOCATED_VUS');
}
if (Boolean(__ENV.FIXTURES) === Boolean(__ENV.POOL) || !Number.isSafeInteger(endOffset)) {
  throw new Error('Set exactly one of FIXTURES or POOL and a valid fixture range');
}

// Keep pool order fixed and reserve a disjoint FIXTURE_OFFSET for each run.
// POOL contains accounts [{accountId, accessToken}] and problems [{problemId, sourceCode}].
function fixturesFromPool(pool) {
  if (!Array.isArray(pool?.accounts) || pool.accounts.length < 2 || !Array.isArray(pool.problems)) {
    throw new Error('POOL must have at least two test accounts and a list of test problems');
  }
  const { accounts, problems } = pool;
  if (
    accounts.some((account) => !isId(account?.accountId) || !isToken(account.accessToken)) ||
    new Set(accounts.map((account) => account.accountId)).size !== accounts.length ||
    new Set(accounts.map((account) => account.accessToken)).size !== accounts.length
  ) {
    throw new Error('POOL accounts must have distinct IDs and valid, distinct access tokens');
  }
  if (
    problems.some((problem) => !isId(problem?.problemId) || !isSource(problem.sourceCode)) ||
    new Set(problems.map((problem) => problem.problemId)).size !== problems.length
  ) {
    throw new Error('POOL problems must have distinct IDs and non-empty Python answers');
  }
  if (endOffset > accounts.length * problems.length) {
    throw new Error(`POOL needs at least ${endOffset} account and problem pairs for this fixture range`);
  }

  return Array.from({ length: requiredFixtures }, (_, index) => {
    const position = fixtureOffset + index;
    const account = accounts[position % accounts.length];
    const problem = problems[Math.floor(position / accounts.length)];
    return {
      accountId: account.accountId,
      accessToken: account.accessToken,
      problemId: problem.problemId,
      sourceCode: problem.sourceCode,
    };
  });
}

const fixtures = new SharedArray('Wade submission fixtures', () => {
  let input;
  try {
    input = JSON.parse(open(__ENV.POOL || __ENV.FIXTURES));
  } catch (_) {
    throw new Error('Could not read the Wade test pool or fixtures as JSON');
  }
  if (__ENV.POOL) return fixturesFromPool(input);

  const rows = input;
  if (!Array.isArray(rows) || rows.length < endOffset) {
    throw new Error(`Need at least ${endOffset} submission fixtures for this fixture range`);
  }
  const pairs = new Set();
  rows.forEach((row, index) => {
    if (!isId(row?.accountId) || !isId(row.problemId) || !isToken(row.accessToken) || !isSource(row.sourceCode)) {
      throw new Error(`Invalid submission fixture at row ${index + 1}`);
    }
    const pair = `${row.accountId}:${row.problemId}`;
    if (pairs.has(pair)) {
      throw new Error(`Duplicate account and problem pair in fixtures at row ${index + 1}`);
    }
    pairs.add(pair);
  });
  return rows.slice(fixtureOffset, endOffset);
});

export const options = {
  scenarios: {
    submissions: {
      executor: 'constant-arrival-rate',
      rate,
      timeUnit: '1s',
      duration: `${durationSeconds}s`,
      preAllocatedVUs: vus,
      maxVUs: maxVus,
      gracefulStop: '20s',
    },
  },
  tags: { testid: testId },
  thresholds: { checks: ['rate>0.99'], dropped_iterations: ['count==0'] },
};

export default function () {
  const index = exec.scenario.iterationInTest;
  // k6 can start an iteration at the duration boundary.
  if (index >= requiredFixtures) return;
  const fixture = fixtures[index];

  const trace = `${testId}:${index}`;
  const sentAt = new Date().toISOString();
  attempted.add(1);
  const response = http.post(
    `${baseUrl}/api/problems/${fixture.problemId}/code-submissions`,
    JSON.stringify({ language: 'PYTHON', source_code: `${fixture.sourceCode}\n# ${trace}\n` }),
    {
      headers: {
        Cookie: `accessToken=${fixture.accessToken}`,
        'Content-Type': 'application/json',
        'X-Load-Test-ID': testId,
      },
      tags: { name: 'code-submissions' },
      redirects: 0,
      timeout: '17s',
    },
  );

  let data;
  if (response.status === 200) {
    try {
      data = response.json('data');
    } catch (_) {
      data = undefined;
    }
  }
  const completed = !!data && data.problem_id === fixture.problemId &&
    data.judging_status === 'COMPLETED' && data.judging_result === 'CORRECT' &&
    data.total_test_count > 0 && data.passed_test_count === data.total_test_count &&
    data.submitted_count === 1;
  let outcome = 'unexpected_result';
  if (completed) outcome = 'completed';
  else if (response.status === 429) outcome = 'rate_limited';
  else if (!response.status) outcome = 'transport_failure';
  else if (response.status !== 200) outcome = 'http_error';
  outcomes.add(1, { outcome });
  check(response, { 'fresh submission completed with the expected result': () => completed });
  console.log(JSON.stringify({
    trace, sentAt, accountId: fixture.accountId, problemId: fixture.problemId,
    http: response.status, outcome, elapsedMs: response.timings.duration,
  }));
}
