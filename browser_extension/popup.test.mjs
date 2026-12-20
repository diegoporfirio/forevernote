import { createRequire } from 'node:module';
import assert from 'node:assert/strict';
import { test } from 'node:test';

const require = createRequire(import.meta.url);
const {
  isAllowedAppUrl,
  truncateCaptureText,
  buildCaptureTargetUrl,
  MAX_CAPTURE_TEXT,
  MAX_CAPTURE_URL,
} = require('./popup.js');

test('app URL policy allows https and loopback http only', () => {
  assert.equal(isAllowedAppUrl('https://app.example.com/web/'), true);
  assert.equal(isAllowedAppUrl('http://localhost:8080/'), true);
  assert.equal(isAllowedAppUrl('http://127.0.0.1:8080/'), true);
  assert.equal(isAllowedAppUrl('http://app.example.com/'), false);
  assert.equal(isAllowedAppUrl('http://192.168.1.10:8080/'), false);
  assert.equal(isAllowedAppUrl('javascript:alert(1)'), false);
  assert.equal(isAllowedAppUrl('não é url'), false);
});

test('capture text truncates at the limit with an ellipsis', () => {
  assert.equal(truncateCaptureText('abc'), 'abc');
  const long = 'x'.repeat(MAX_CAPTURE_TEXT + 500);
  const truncated = truncateCaptureText(long);
  // slice(limit) + '\n…' preserved from the original popup behavior.
  assert.equal(truncated.length, MAX_CAPTURE_TEXT + 2);
  assert.ok(truncated.endsWith('…'));
});

test('buildCaptureTargetUrl encodes the payload as query params', () => {
  const built = buildCaptureTargetUrl('https://app.example.com/web/', {
    title: 'Título & teste',
    url: 'https://example.com/post?a=1&b=2',
    text: 'olá mundo',
  });
  assert.equal(built.error, undefined);
  const url = new URL(built.url);
  assert.equal(url.searchParams.get('captureTitle'), 'Título & teste');
  assert.equal(url.searchParams.get('captureUrl'), 'https://example.com/post?a=1&b=2');
  assert.equal(url.searchParams.get('captureText'), 'olá mundo');
});

test('buildCaptureTargetUrl rejects invalid app URLs', () => {
  const built = buildCaptureTargetUrl('http://app.example.com/', {
    title: '',
    url: '',
    text: 'oi',
  });
  assert.equal(built.error, 'invalid-url');
});

test('buildCaptureTargetUrl rejects URLs over the length guard', () => {
  const built = buildCaptureTargetUrl('https://app.example.com/', {
    title: 't'.repeat(40000),
    url: 'https://example.com/',
    text: 'oi',
  });
  assert.ok(MAX_CAPTURE_URL > 0);
  assert.equal(built.error, 'too-large');
});
