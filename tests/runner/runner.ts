import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { mkdirSync, readdirSync, readFileSync } from 'node:fs'
import { availableParallelism } from 'node:os'
import { join, resolve } from 'node:path'
import { runNodeBaselineCached } from './parallel-runner.ts'

export const win = process.platform === 'win32'
export const cli = resolve(import.meta.dirname, '../../jex.ts')

export type SpawnResult = { status: number | null; stdout: string; stderr: string }

export function spawnAsync(
  exe: string,
  args: string[],
  opts: { cwd?: string; env?: NodeJS.ProcessEnv; timeout?: number } = {},
): Promise<SpawnResult> {
  return new Promise((done, fail) => {
    const child = spawn(exe, args, {
      cwd: opts.cwd,
      env: opts.env,
      windowsHide: true,
      stdio: ['ignore', 'pipe', 'pipe'],
    })
    let stdout = ''
    let stderr = ''
    const timer = setTimeout(() => {
      child.kill()
      fail(Error(`timeout running ${exe} ${args.join(' ')}`))
    }, opts.timeout ?? 420000)
    child.stdout.setEncoding('utf8')
    child.stderr.setEncoding('utf8')
    child.stdout.on('data', (d: string) => {
      stdout += d
    })
    child.stderr.on('data', (d: string) => {
      stderr += d
    })
    child.on('error', (err) => {
      clearTimeout(timer)
      fail(err)
    })
    child.on('close', (status) => {
      clearTimeout(timer)
      done({ status, stdout, stderr })
    })
  })
}

export async function runOk(
  exe: string,
  args: string[],
  opts: { cwd?: string; env?: NodeJS.ProcessEnv; timeout?: number } = {},
): Promise<string> {
  const p = await spawnAsync(exe, args, opts)
  assert.equal(p.status, 0, p.stderr)
  return p.stdout
}

export type RunnerHooks = {
  tmp: string
  add: (fn: () => Promise<void>) => void
  pass: (label: string) => void
  compare: (file: string, ...inputs: string[][]) => void
  checkCollections: (
    file: string,
    flags: string[],
    inputs: string[][],
    after?: (binary: string) => Promise<void>,
  ) => void
  rejectCall: (binary: string, arg: string, reason: RegExp) => Promise<void>
  checkUncaught: (binary: string, arg: string, pattern: RegExp) => Promise<void>
}

export class TestRunner implements RunnerHooks {
  tmp: string
  tasks: (() => Promise<void>)[] = []
  cases = 0
  serial = 0

  constructor(tmp: string) {
    this.tmp = tmp
  }

  add = (fn: () => Promise<void>) => {
    this.tasks.push(fn)
  }

  pass = (label: string) => {
    console.log('PASS', ++this.cases, label)
  }

  compare = (file: string, ...inputs: string[][]) => {
    const resolved = resolve(file)
    const dir = join(this.tmp, `isolated ${this.serial++}`)
    this.add(async () => {
      mkdirSync(dir)
      const exe = join(dir, win ? 'test.exe' : 'test')
      await runOk(process.execPath, [cli, 'build', resolved, '-o', exe])
      assert.equal(readdirSync(dir).length, 1)
      if (win) {
        const bytes = readFileSync(exe)
        assert.equal(bytes.toString('ascii', 0, 2), 'MZ')
        const pe = bytes.readUInt32LE(60)
        assert.equal(bytes.readUInt32LE(pe), 0x4550)
        assert.doesNotMatch(bytes.toString('latin1'), /(?:node|v8|libnode)\.dll/i)
      }
      for (const args of inputs) {
        const [expected, actual] = await Promise.all([
          runNodeBaselineCached(resolved, args, spawnAsync),
          runOk(exe, args, {
            cwd: dir,
            env: win ? { SystemRoot: process.env.SystemRoot, PATH: '' } : { PATH: '' },
          }),
        ])
        assert.equal(actual, expected)
        console.log('PASS', ++this.cases, JSON.stringify(actual.trim()))
      }
    })
  }

  checkCollections = (
    file: string,
    flags: string[],
    inputs: string[][],
    after?: (binary: string) => Promise<void>,
  ) => {
    const id = this.serial++
    this.add(async () => {
      const exe = join(this.tmp, `col-${id}${win ? '.exe' : ''}`)
      await runOk(process.execPath, [cli, 'build', file, ...flags, '--memory-stats', '-o', exe])
      for (const args of inputs) {
        const [p, expected] = await Promise.all([
          spawnAsync(exe, args, { timeout: 180000 }),
          runNodeBaselineCached(file, args, spawnAsync),
        ])
        assert.equal(p.status, 0, `${file} ${flags.join(' ')} ${args.join(' ')}\n${p.stderr}`)
        assert.equal(p.stdout, expected)
        const mem = /JEX_MEMORY mode=\S+ allocated=(\d+) freed=(\d+) live_bytes=(\d+)/.exec(
          p.stderr,
        )
        assert.ok(mem, p.stderr)
        assert.equal(mem[1], mem[2], p.stderr)
        assert.equal(mem[3], '0', p.stderr)
        const stats = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) peak_live=(\d+)/.exec(p.stderr)
        if (stats) {
          assert.equal(stats[1], stats[2])
          assert.ok(
            Number(stats[3]) > 0 && Number(stats[3]) < 64,
            `${file} ${args.join(',')}: ${p.stderr}`,
          )
        }
        console.log('PASS', ++this.cases, flags, args, stats ? stats[0] : mem[0])
      }
      if (after) {
        await after(exe)
      }
    })
  }

  rejectCall = async (binary: string, arg: string, reason: RegExp) => {
    const p = await spawnAsync(binary, [arg], { timeout: 10000 })
    assert.equal(p.status, 2, p.stderr)
    assert.match(p.stderr, reason)
  }

  checkUncaught = async (binary: string, arg: string, pattern: RegExp) => {
    const p = await spawnAsync(binary, [arg], { timeout: 10000 })
    assert.equal(p.status, 1, p.stderr)
    assert.match(p.stderr, pattern)
    assert.match(p.stderr, /live_bytes=0 /)
    assert.match(p.stderr, /JEX_COLLECTIONS created=(\d+) destroyed=\1 /)
  }

  async runAll(options?: { jobs?: number }) {
    if (!this.tasks.length) {
      return
    }
    // Warm the generator cache with the first task before fanning out workers.
    await this.tasks[0]()
    let cursor = 1
    let firstError: unknown = null
    const envJobs = Number(process.env.JEX_TEST_JOBS)
    let limit = Math.min(Math.max(2, availableParallelism()), 10)
    if (options?.jobs && Number.isInteger(options.jobs) && options.jobs > 0) {
      limit = options.jobs
    } else if (Number.isInteger(envJobs) && envJobs > 0) {
      limit = envJobs
    }
    const workers = Array.from({ length: Math.min(limit, this.tasks.length - 1) }, async () => {
      while (firstError === null && cursor < this.tasks.length) {
        const next = this.tasks[cursor++]
        try {
          await next()
        } catch (err) {
          if (firstError === null) {
            firstError = err
          }
          break
        }
      }
    })
    await Promise.all(workers)
    if (firstError !== null) {
      throw firstError
    }
  }
}
