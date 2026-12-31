import { Command, CommanderError } from 'commander'
import { formatDeploySummary, formatInspectSummary, parsePort } from './format.ts'

interface GlobalOptions {
  verbose?: boolean
}

interface DeployOptions {
  env: string
  port: number
  dryRun?: boolean
}

interface InspectOptions {
  json?: boolean
}

interface RunState {
  dumpHelp: boolean
}

function writeOut(text: string): void {
  process.stdout.write(text)
}

function writeErr(text: string): void {
  process.stderr.write(text)
}

function buildProgram(capturedErr: string[], state: RunState): Command {
  const program = new Command()
  program
    .name('jex-ctl')
    .description('Multi-command CLI fixture using commander, chalk, and picocolors')
    .version('1.0.0', '-V, --version', 'output the version number')
    .option('-v, --verbose', 'enable verbose diagnostics', false)
    .configureOutput({
      writeOut: (s: string) => writeOut(s),
      writeErr: (s: string) => {
        capturedErr.push(s)
      },
      outputError: (s: string, write: (str: string) => void) => {
        write(`[ERR] ${s}`)
      },
    })
    .exitOverride()

  program
    .command('deploy')
    .description('deploy artifacts to an environment')
    .requiredOption('-e, --env <name>', 'target environment')
    .option('-p, --port <number>', 'service port', parsePort, 8080)
    .option('--dry-run', 'simulate without publishing', false)
    .argument('<files...>', 'artifact files to deploy')
    .action((files: string[], opts: DeployOptions, cmd: Command) => {
      const globals = cmd.optsWithGlobals<GlobalOptions>()
      const line = formatDeploySummary(
        opts.env,
        opts.port,
        files,
        Boolean(globals.verbose),
        Boolean(opts.dryRun),
      )
      writeOut(`${line}\n`)
    })

  const inspect = program
    .command('inspect')
    .description('inspect runtime metadata and configuration')

  inspect
    .command('config')
    .description('inspect config keys')
    .option('--json', 'output JSON format', false)
    .argument('[keys...]', 'config keys to display')
    .action((keys: string[], opts: InspectOptions, cmd: Command) => {
      const globals = cmd.optsWithGlobals<GlobalOptions>()
      const line = formatInspectSummary(
        'config',
        keys,
        Boolean(opts.json),
        Boolean(globals.verbose),
      )
      writeOut(`${line}\n`)
    })

  inspect
    .command('help-dump')
    .description('print generated root helpInformation()')
    .action(() => {
      state.dumpHelp = true
    })

  return program
}

function main(): void {
  const capturedErr: string[] = []
  const state: RunState = { dumpHelp: false }
  const program = buildProgram(capturedErr, state)
  try {
    program.parse(process.argv)
    if (state.dumpHelp) {
      writeOut(program.helpInformation())
    }
  } catch (err: unknown) {
    if (err instanceof CommanderError) {
      if (err.exitCode === 0) {
        return
      }
      const joined = capturedErr.join('')
      if (joined.length > 0) {
        writeErr(joined)
      }
      writeErr(`CODE=${err.code} EXIT=${err.exitCode}\n`)
      process.exitCode = err.exitCode
      return
    }
    throw err
  }
}

main()
