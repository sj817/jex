import { createGateway } from './gateway.ts'
import type { CheckRecord } from './types.ts'

async function runChecks(): Promise<void> {
  const { app, logs } = createGateway()
  const checks: CheckRecord[] = []

  const pingRes = await app.request('http://localhost/api/ping', {
    headers: { Origin: 'https://example.com', 'X-Request-Id': 'req-68-1' },
  })
  const pingOk =
    pingRes.status === 200 &&
    pingRes.headers.get('access-control-allow-origin') === 'https://example.com' &&
    pingRes.headers.get('x-request-id') === 'req-68-1' &&
    pingRes.headers.get('x-content-type-options') === 'nosniff' &&
    Boolean(pingRes.headers.get('server-timing'))
  checks.push({ name: 'ping', status: pingRes.status, ok: pingOk })
  console.log('ping', pingRes.status, pingOk, await pingRes.text())

  const prettyRes = await app.request('http://localhost/api/ping?pretty', {
    headers: { 'X-Request-Id': 'req-68-2' },
  })
  const prettyBody = await prettyRes.text()
  const prettyOk = prettyRes.status === 200 && prettyBody.includes('\n  "ok": true')
  checks.push({ name: 'pretty', status: prettyRes.status, ok: prettyOk })
  console.log('pretty', prettyRes.status, prettyOk, JSON.stringify(prettyBody))

  const tooLargeRes = await app.request('http://localhost/api/echo', {
    method: 'POST',
    headers: { 'Content-Type': 'text/plain' },
    body: 'a'.repeat(200),
  })
  checks.push({
    name: 'body-limit-reject',
    status: tooLargeRes.status,
    ok: tooLargeRes.status === 413,
  })

  const echoRes = await app.request('http://localhost/api/echo', {
    method: 'POST',
    headers: { 'Content-Type': 'text/plain' },
    body: 'hello',
  })
  checks.push({ name: 'body-limit-accept', status: echoRes.status, ok: echoRes.status === 200 })
  console.log('limit', tooLargeRes.status, echoRes.status, await echoRes.text())

  const etagRes = await app.request('http://localhost/api/etag', {
    headers: { 'X-Request-Id': 'req-68-3' },
  })
  const tag = etagRes.headers.get('etag') ?? ''
  const etagBody = await etagRes.text()
  const etag304 = await app.request('http://localhost/api/etag', {
    headers: { 'X-Request-Id': 'req-68-4', 'If-None-Match': tag },
  })
  const etagOk = etagRes.status === 200 && tag.length > 0 && etag304.status === 304
  checks.push({ name: 'etag', status: etagRes.status, ok: etagOk })
  console.log('etag', etagRes.status, etag304.status, tag, etagBody)

  const bearerDeny = await app.request('http://localhost/bearer/ok', {
    headers: { 'X-Request-Id': 'req-68-5' },
  })
  const bearerBad = await app.request('http://localhost/bearer/ok', {
    headers: { 'X-Request-Id': 'req-68-6', Authorization: 'Bearer wrong-token' },
  })
  const bearerOkRes = await app.request('http://localhost/bearer/ok', {
    headers: { 'X-Request-Id': 'req-68-7', Authorization: 'Bearer secret-token-68' },
  })
  const bearerOk =
    bearerDeny.status === 401 && bearerBad.status === 401 && bearerOkRes.status === 200
  checks.push({ name: 'bearer-auth', status: bearerOkRes.status, ok: bearerOk })
  console.log(
    'bearer',
    bearerDeny.status,
    bearerBad.status,
    bearerOkRes.status,
    await bearerOkRes.text(),
  )

  const basicDeny = await app.request('http://localhost/basic/ok', {
    headers: { 'X-Request-Id': 'req-68-8' },
  })
  const basicOkRes = await app.request('http://localhost/basic/ok', {
    headers: {
      'X-Request-Id': 'req-68-9',
      Authorization: 'Basic ' + btoa('admin:pw-68'),
    },
  })
  const basicOk = basicDeny.status === 401 && basicOkRes.status === 200
  checks.push({ name: 'basic-auth', status: basicOkRes.status, ok: basicOk })
  console.log('basic', basicDeny.status, basicOkRes.status, await basicOkRes.text())

  const allOk = checks.every((item) => item.ok)
  console.log('summary', checks.length, allOk, logs.length)
}

await runChecks()
