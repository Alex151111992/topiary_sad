// Load test of the public, cacheable parts of the site.
// Login and the callback form are rate-limited per address on purpose and are not loaded here:
// from a single runner they would only measure the limiter.
//
//   k6 run -e BASE_URL=https://staging.example -e VUS=10 -e DURATION=1m loadtest/k6.js
import http from 'k6/http';
import encoding from 'k6/encoding';
import { check, sleep } from 'k6';

const BASE = (__ENV.BASE_URL || '').replace(/\/$/, '');
if (!BASE.startsWith('http')) throw new Error('set BASE_URL');
const VUS = Number(__ENV.VUS || 10);
const DURATION = __ENV.DURATION || '1m';
const headers = __ENV.BASIC_AUTH ? { Authorization: `Basic ${encoding.b64encode(__ENV.BASIC_AUTH)}` } : {};

export const options = {
  scenarios: {
    visitors: {
      executor: 'ramping-vus',
      startVUs: 1,
      stages: [
        { duration: '20s', target: VUS },
        { duration: DURATION, target: VUS },
        { duration: '10s', target: 0 },
      ],
    },
  },
  thresholds: {
    http_req_failed: ['rate<0.01'],
    'http_req_duration{page:home}': ['p(95)<800'],
    'http_req_duration{page:catalog}': ['p(95)<800'],
    'http_req_duration{page:calculate}': ['p(95)<500'],
    checks: ['rate>0.99'],
  },
};

export default function () {
  const home = http.get(`${BASE}/`, { headers, tags: { page: 'home' } });
  check(home, { 'home 200': (r) => r.status === 200 });

  http.get(`${BASE}/style.css`, { headers, tags: { page: 'static' } });

  const catalog = http.get(`${BASE}/api/catalog`, { headers, tags: { page: 'catalog' } });
  check(catalog, { 'catalog has products': (r) => r.status === 200 && Array.isArray(r.json('products')) });

  const calc = http.get(`${BASE}/calculate.php?height=50&width=50&depth=50`, { headers, tags: { page: 'calculate' } });
  check(calc, { 'calculator works': (r) => r.status === 200 && r.json('price') === 10000 });

  sleep(1 + Math.random() * 2);
}
