import http from 'k6/http';
import { check, sleep } from 'k6';

const baseUrl = __ENV.BASE_URL || 'https://wade.cosmoscode.site';
const testId = __ENV.TEST_ID || 'manual';

export const options = {
  vus: Number.parseInt(__ENV.VUS || '2', 10),
  duration: __ENV.DURATION || '2m',
  thresholds: {
    checks: ['rate>0.99'],
    http_req_failed: ['rate<0.01'],
    http_req_duration: ['p(95)<1000'],
  },
  tags: {
    scenario: 'gateway-smoke',
    testid: testId,
  },
};

export default function () {
  const response = http.get(`${baseUrl}/api/daily-problems`, {
    headers: {
      'User-Agent': `cosmos-k6-observability/${testId}`,
      'X-Load-Test-ID': testId,
    },
    tags: {
      endpoint: 'daily-problems',
    },
  });

  check(response, {
    'gateway returns HTTP 200': (result) => result.status === 200,
  });
  sleep(1);
}
