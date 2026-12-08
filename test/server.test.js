import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from '../src/server.js';

let server;
let baseUrl;
before(async () => {
  server = createServer();
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  baseUrl = `http://127.0.0.1:${server.address().port}`;
});
after(async () => new Promise((resolve, reject) => server.close((error) => error ? reject(error) : resolve())));

test('GET / returns service message, status, and version', async () => {
  const response = await fetch(`${baseUrl}/`);
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { message: 'Hello from DevOps Task!', status: 'running', version: '1.0.0' });
});

test('GET /health reports healthy', async () => {
  const response = await fetch(`${baseUrl}/health`);
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { status: 'healthy' });
});

test('GET /metrics exposes request, error, and latency metrics', async () => {
  await fetch(`${baseUrl}/missing`);
  const response = await fetch(`${baseUrl}/metrics`);
  const body = await response.text();
  assert.match(body, /http_requests_total/);
  assert.match(body, /http_errors_total/);
  assert.match(body, /http_request_duration_seconds_bucket/);
  assert.match(body, /http_request_duration_seconds_count/);
});

test('unknown paths return 404 and non-GET methods return 405', async () => {
  assert.equal((await fetch(`${baseUrl}/missing`)).status, 404);
  assert.equal((await fetch(baseUrl, { method: 'POST' })).status, 405);
  const metrics = await (await fetch(`${baseUrl}/metrics`)).text();
  assert.match(metrics, /http_requests_total\{method="GET",route="other"/);
  assert.doesNotMatch(metrics, /route="\/missing"/);
});

test('metrics preserve the request method and count error responses', async () => {
  await fetch(baseUrl, { method: 'POST' });
  const response = await fetch(`${baseUrl}/metrics`);
  const body = await response.text();
  const postRequestSample = body.split('\n').find((line) => line.startsWith('http_requests_total{method="POST",route="/",environment='));
  const postErrorSample = body.split('\n').find((line) => line.startsWith('http_errors_total{method="POST",route="/",environment='));
  assert.ok(postRequestSample);
  assert.ok(Number(postRequestSample.split(' ').at(-1)) >= 1);
  assert.ok(postErrorSample);
  assert.ok(Number(postErrorSample.split(' ').at(-1)) >= 1);
  const histogramCount = body.split('\n').find((line) => line.startsWith('http_request_duration_seconds_count{environment='));
  assert.ok(histogramCount);
  assert.ok(Number(histogramCount.split(' ').at(-1)) >= 1);
});
