import chalk from 'chalk'
import { InvalidArgumentError } from 'commander'
import pc from 'picocolors'

export function parsePort(value: string): number {
  const parsed = Number.parseInt(value, 10)
  if (!Number.isFinite(parsed) || String(parsed) !== value || parsed < 1 || parsed > 65535) {
    throw new InvalidArgumentError(`Invalid port: ${value}. Expected integer 1-65535.`)
  }
  return parsed
}

export function formatDeploySummary(
  target: string,
  port: number,
  files: string[],
  verbose: boolean,
  dryRun: boolean,
): string {
  const header = chalk.bold.cyan('DEPLOY')
  const badge = dryRun ? pc.yellow('[DRY-RUN]') : chalk.green.bold('[LIVE]')
  const lines = [
    `${header} ${badge} target=${chalk.green.underline(target)} port=${pc.magenta(String(port))}`,
    `files(${files.length}): ${files.map((f) => pc.bold(f)).join(', ')}`,
  ]
  if (verbose) {
    lines.push(pc.dim(`verbose=true nodeEnv=${process.env.NODE_ENV ?? 'default'}`))
  }
  return lines.join('\n')
}

export function formatInspectSummary(
  section: string,
  keys: string[],
  jsonMode: boolean,
  verbose: boolean,
): string {
  if (jsonMode) {
    return JSON.stringify({ section, keys, verbose })
  }
  const title = chalk.bold.blue(`INSPECT:${section}`)
  const body = keys.length > 0 ? keys.map((k) => pc.cyan(k)).join(', ') : pc.dim('(all)')
  return `${title} -> ${body}${verbose ? pc.dim(' [verbose]') : ''}`
}
