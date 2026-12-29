// Stage 22 ARC & --no-arc fixture: EventEmitter.prototype introspection & fresh-object copy, HTTP metadata, sync file byte-range slice.
import EventEmitter from 'node:events'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'

function checkEventProto(): string {
  const proto: any = EventEmitter.prototype
  const names = Object.getOwnPropertyNames(EventEmitter.prototype)
  const hasCore =
    typeof proto === 'object' &&
    names.includes('on') &&
    names.includes('once') &&
    names.includes('off') &&
    names.includes('emit') &&
    names.includes('listeners') &&
    names.includes('listenerCount')

  // Fresh-object Object.assign is valid in both ARC and --no-arc (no mutation of existing objects).
  const copied: any = Object.assign({}, EventEmitter.prototype)
  const copiedOk =
    Object.hasOwn(copied, 'on') &&
    typeof copied.on === 'function' &&
    typeof copied.once === 'function' &&
    typeof copied.off === 'function' &&
    typeof copied.emit === 'function'
  return `${hasCore}|${copiedOk}`
}

function checkHttpMeta(idx: number): string {
  const req = new Request('http://127.0.0.1/echo', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ msg: `n${idx}`, n: idx + 1 }),
  })
  const res = new Response('Hello-Jex!', {
    status: 200,
    headers: { 'content-type': 'text/plain' },
  })
  const s200 = http.STATUS_CODES[200]
  const s201 = http.STATUS_CODES[201]
  const hasPost = http.METHODS.includes('POST')
  return `${s200}|${s201}|${hasPost}|${req.method}|${req.headers.get('content-type')}|${res.status}`
}

function checkFileSlice(): string {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'jex-routea-na50-'))
  try {
    const tmpFile = path.join(tmpDir, 'payload.txt')
    fs.writeFileSync(tmpFile, '__Hello-Jex!__tail', 'utf8')
    const raw = fs.readFileSync(tmpFile)
    return `${Buffer.isBuffer(raw)}|${raw.subarray(2, 12).toString('utf8')}`
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true })
  }
}

function runOnce(idx: number): string {
  return `${checkEventProto()}|${checkHttpMeta(idx)}|${checkFileSlice()}`
}

const rounds = process.argv[2] === 'long' ? 40 : 2
let last = ''
for (let i = 0; i < rounds; i++) {
  last = runOnce(i)
}
console.log(rounds, last)
