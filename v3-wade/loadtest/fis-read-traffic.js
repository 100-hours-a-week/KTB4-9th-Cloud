import http from 'k6/http';
import { check } from 'k6';

const testId = __ENV.TEST_ID || 'wade-worker-50rps';
const duration = __ENV.DURATION || '8m';
const url = 'https://wade.cosmoscode.site/api/daily-problems';

export const options = {
  scenarios: {
    warmup: {
      executor: 'constant-arrival-rate',
      rate: 10,
      timeUnit: '1s',
      duration: '20s',
      preAllocatedVUs: 15,
      maxVUs: 20,
      gracefulStop: '2s',
    },
    steady: {
      executor: 'constant-arrival-rate',
      rate: 50,
      timeUnit: '1s',
      startTime: '22s',
      duration,
      preAllocatedVUs: 55,
      maxVUs: 75,
      gracefulStop: '2s',
    },
  },
  tags: { testid: testId },
  thresholds: {
    'checks{scenario:warmup}': [{ threshold: 'rate>0.99', abortOnFail: true, delayAbortEval: '12s' }],
    'checks{scenario:steady}': [{ threshold: 'rate>0.99', abortOnFail: true, delayAbortEval: '35s' }],
    'http_req_duration{scenario:steady}': ['p(95)<1000'],
    'dropped_iterations{scenario:steady}': ['count==0'],
  },
};

export default function () {
  const result = http.get(url, {
    headers: {
      'User-Agent': `cosmos-k6-observability/${testId}`,
      'X-Load-Test-ID': testId,
    },
    tags: { name: 'daily-problems' },
    redirects: 0,
    timeout: '1500ms',
  });
  check(result, {
    'daily problems returned the expected response': (response) => {
      if (response.status !== 200) return false;
      try {
        return response.json('message') === 'daily_problems_retrieval_success';
      } catch (_) {
        return false;
      }
    },
  });
}
