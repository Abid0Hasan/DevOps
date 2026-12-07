import http from 'node:http';
import process from 'node:process';

const PORT = Number.parseInt(process.env.PORT ?? '8080', 10);
const LOG_LEVEL = process.env.LOG_LEVEL ?? 'info';
const ENVIRONMENT = process.env.ENVIRONMENT ?? 'development';
const APP_VERSION = process.env.APP_VERSION ?? '1.0.0';
const allowedLevels = new Set(['debug', 'info', 'warn', 'error']);
if (!Number.isInteger(PORT) || PORT < 1 || PORT > 65535) throw new Error('PORT must be an integer between 1 and 65535');
if (!allowedLevels.has(LOG_LEVEL)) throw new Error('LOG_LEVEL must be debug, info, warn, or error');

const priorities = { debug: 10, info: 20, warn: 30, error: 40 };
function log(level, fields) {
  if (priorities[level] < priorities[LOG_LEVEL]) return;
  process.stdout.write(`${JSON.stringify({ timestamp: new Date().toISOString(), level, environment: ENVIRONMENT, ...fields })}\n`);
}

const requestCounts = new Map();
const errorCounts = new Map();
const durationBuckets = [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10];
const durationCounts = new Map(durationBuckets.map((bound) => [bound, 0]));
let durationSum = 0;
let durationCount = 0;
let shuttingDown = false;

function increment(map, key) { map.set(key, (map.get(key) ?? 0) + 1); }
function escapeLabel(value) { return String(value).replaceAll('\\', '\\\\').replaceAll('"', '\\"').replaceAll('\n', '\\n'); }
function metricsText() {
  const lines = [
    '# HELP http_requests_total Total HTTP requests.',
    '# TYPE http_requests_total counter',
    ...[...requestCounts].map(([route, count]) => `http_requests_total{method="GET",route="${escapeLabel(route)}"} ${count}`),
    '# HELP http_errors_total Total HTTP error responses.',
    '# TYPE http_errors_total counter',
    ...[...errorCounts].map(([route, count]) => `http_errors_total{method="GET",route="${escapeLabel(route)}"} ${count}`),
    '# HELP http_request_duration_seconds HTTP request duration in seconds.',
    '# TYPE http_request_duration_seconds histogram',
  ];
  for (const bound of durationBuckets) {
    lines.push(`http_request_duration_seconds_bucket{le="${bound}"} ${durationCounts.get(bound)}`);
  }
  lines.push(`http_request_duration_seconds_bucket{le="+Inf"} ${durationCount}`);
  lines.push(`http_request_duration_seconds_sum ${durationSum.toFixed(6)}`);
  lines.push(`http_request_duration_seconds_count ${durationCount}`);
  return `${lines.join('\n')}\n`;
}

export function createServer() {
  return http.createServer((req, res) => {
    const started = process.hrtime.bigint();
    const route = req.url?.split('?')[0] ?? '/';
    const method = req.method ?? 'GET';
    let status = 200;
    let body;
    if (method !== 'GET') {
      status = 405;
      res.setHeader('Allow', 'GET');
      res.setHeader('Content-Type', 'application/json; charset=utf-8');
      body = JSON.stringify({ error: 'Method not allowed' });
    } else if (route === '/') {
      res.setHeader('Content-Type', 'application/json; charset=utf-8');
      body = JSON.stringify({ message: 'Hello from DevOps Task!', status: 'running', version: APP_VERSION });
    } else if (route === '/health') {
      status = shuttingDown ? 503 : 200;
      res.setHeader('Content-Type', 'application/json; charset=utf-8');
      body = JSON.stringify({ status: shuttingDown ? 'shutting_down' : 'healthy' });
    } else if (route === '/metrics') {
      res.setHeader('Content-Type', 'text/plain; version=0.0.4; charset=utf-8');
      body = metricsText();
    } else {
      status = 404;
      res.setHeader('Content-Type', 'application/json; charset=utf-8');
      body = JSON.stringify({ error: 'Not found' });
    }
    res.statusCode = status;
    res.end(body);

    increment(requestCounts, route);
    if (status >= 400) increment(errorCounts, route);
    const duration = Number(process.hrtime.bigint() - started) / 1e9;
    durationCount += 1;
    durationSum += duration;
    for (const bound of durationBuckets) if (duration <= bound) durationCounts.set(bound, durationCounts.get(bound) + 1);
    log(status >= 500 ? 'error' : status >= 400 ? 'warn' : 'info', {
      method, path: route, status, duration_seconds: Number(duration.toFixed(6)),
    });
  });
}

if (process.argv[1] && new URL(import.meta.url).pathname === process.argv[1].replaceAll('\\', '/')) {
  const server = createServer();
  server.listen(PORT, '0.0.0.0', () => log('info', { event: 'server_started', port: PORT }));
  const shutdown = (signal) => {
    if (shuttingDown) return;
    shuttingDown = true;
    log('info', { event: 'shutdown_started', signal });
    server.close((error) => {
      if (error) {
        log('error', { event: 'shutdown_failed', error: error.message });
        process.exitCode = 1;
      } else {
        log('info', { event: 'server_stopped' });
      }
    });
    setTimeout(() => { log('error', { event: 'shutdown_timeout' }); process.exit(1); }, 10000).unref();
  };
  process.on('SIGTERM', () => shutdown('SIGTERM'));
  process.on('SIGINT', () => shutdown('SIGINT'));
}
