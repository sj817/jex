import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, rmSync, writeFileSync } from 'node:fs'
import os from 'node:os'
import { join } from 'node:path'

export type SpawnSpec = {
  readonly cmd: string
  readonly args: readonly string[]
}

const LAUNCHER_ZIG_SRC = [
  'const CREATE_SUSPENDED: u32 = 0x00000004;',
  'const CREATE_UNICODE_ENVIRONMENT: u32 = 0x00000400;',
  'const STARTF_USESTDHANDLES: u32 = 0x00000100;',
  'const NORMAL_PRIORITY_CLASS: u32 = 0x00000020;',
  'const HIGH_PRIORITY_CLASS: u32 = 0x00000080;',
  'const PROCESS_POWER_THROTTLING: i32 = 4;',
  'const THROTTLING_CURRENT_VERSION: u32 = 1;',
  'const THROTTLING_EXECUTION_SPEED: u32 = 0x1;',
  'const THROTTLING_IGNORE_TIMER_RES: u32 = 0x4;',
  'const INFINITE: u32 = 0xFFFFFFFF;',
  'const STD_INPUT_HANDLE: u32 = @bitCast(@as(i32, -10));',
  'const STD_OUTPUT_HANDLE: u32 = @bitCast(@as(i32, -11));',
  'const STD_ERROR_HANDLE: u32 = @bitCast(@as(i32, -12));',
  '',

  'const ProcessPowerThrottlingState = extern struct {',
  '    version: u32,',
  '    control_mask: u32,',
  '    state_mask: u32,',
  '};',
  '',

  'const StartupInfoW = extern struct {',
  '    cb: u32,',
  '    lpReserved: ?[*:0]u16,',
  '    lpDesktop: ?[*:0]u16,',
  '    lpTitle: ?[*:0]u16,',
  '    dwX: u32,',
  '    dwY: u32,',
  '    dwXSize: u32,',
  '    dwYSize: u32,',
  '    dwXCountChars: u32,',
  '    dwYCountChars: u32,',
  '    dwFillAttribute: u32,',
  '    dwFlags: u32,',
  '    wShowWindow: u16,',
  '    cbReserved2: u16,',
  '    lpReserved2: ?*u8,',
  '    hStdInput: ?*anyopaque,',
  '    hStdOutput: ?*anyopaque,',
  '    hStdError: ?*anyopaque,',
  '};',
  '',

  'const ProcessInformation = extern struct {',
  '    hProcess: ?*anyopaque,',
  '    hThread: ?*anyopaque,',
  '    dwProcessId: u32,',
  '    dwThreadId: u32,',
  '};',
  '',

  'extern "kernel32" fn GetCommandLineW() callconv(.winapi) [*:0]u16;',
  'extern "kernel32" fn GetStdHandle(nStdHandle: u32) callconv(.winapi) ?*anyopaque;',
  'extern "kernel32" fn CreateProcessW(',
  '    lpApplicationName: ?[*:0]const u16,',
  '    lpCommandLine: ?[*:0]u16,',
  '    lpProcessAttributes: ?*anyopaque,',
  '    lpThreadAttributes: ?*anyopaque,',
  '    bInheritHandles: i32,',
  '    dwCreationFlags: u32,',
  '    lpEnvironment: ?*anyopaque,',
  '    lpCurrentDirectory: ?[*:0]const u16,',
  '    lpStartupInfo: *StartupInfoW,',
  '    lpProcessInformation: *ProcessInformation,',
  ') callconv(.winapi) i32;',

  'extern "kernel32" fn SetProcessInformation(',
  '    hProcess: *anyopaque,',
  '    processInformationClass: i32,',
  '    processInformation: *const anyopaque,',
  '    processInformationSize: u32,',
  ') callconv(.winapi) i32;',
  'extern "kernel32" fn SetPriorityClass(hProcess: *anyopaque, dwPriorityClass: u32) callconv(.winapi) i32;',
  'extern "kernel32" fn ResumeThread(hThread: *anyopaque) callconv(.winapi) u32;',
  'extern "kernel32" fn WaitForSingleObject(hHandle: *anyopaque, dwMilliseconds: u32) callconv(.winapi) u32;',
  'extern "kernel32" fn GetExitCodeProcess(hProcess: *anyopaque, lpExitCode: *u32) callconv(.winapi) i32;',
  'extern "kernel32" fn CloseHandle(hObject: *anyopaque) callconv(.winapi) i32;',
  'extern "kernel32" fn GetLastError() callconv(.winapi) u32;',
  'extern "kernel32" fn ExitProcess(uExitCode: u32) callconv(.winapi) noreturn;',
  '',

  'fn skipArg0(cmd: [*:0]u16) [*:0]u16 {',
  '    var i: usize = 0;',
  '    while (cmd[i] == 0x20 or cmd[i] == 0x09) : (i += 1) {}',
  '    if (cmd[i] == 0x22) {',
  '        i += 1;',
  '        while (cmd[i] != 0 and cmd[i] != 0x22) : (i += 1) {}',
  '        if (cmd[i] == 0x22) {',
  '            i += 1;',
  '        }',
  '    } else {',
  '        while (cmd[i] != 0 and cmd[i] != 0x20 and cmd[i] != 0x09) : (i += 1) {}',
  '    }',
  '    while (cmd[i] == 0x20 or cmd[i] == 0x09) : (i += 1) {}',
  '    return @ptrCast(cmd + i);',
  '}',
  '',

  'pub fn main() void {',
  '    const tail = skipArg0(GetCommandLineW());',
  '    if (tail[0] == 0) {',
  '        ExitProcess(2);',
  '    }',
  '',
  '    var cmd_buf: [32768]u16 = undefined;',
  '    var len: usize = 0;',
  '    while (tail[len] != 0 and len < cmd_buf.len - 1) : (len += 1) {',
  '        cmd_buf[len] = tail[len];',
  '    }',
  '    cmd_buf[len] = 0;',
  '',
  '    var si: StartupInfoW = .{',
  '        .cb = @sizeOf(StartupInfoW),',
  '        .lpReserved = null,',
  '        .lpDesktop = null,',
  '        .lpTitle = null,',
  '        .dwX = 0,',
  '        .dwY = 0,',
  '        .dwXSize = 0,',
  '        .dwYSize = 0,',
  '        .dwXCountChars = 0,',
  '        .dwYCountChars = 0,',
  '        .dwFillAttribute = 0,',
  '        .dwFlags = STARTF_USESTDHANDLES,',
  '        .wShowWindow = 0,',
  '        .cbReserved2 = 0,',
  '        .lpReserved2 = null,',
  '        .hStdInput = GetStdHandle(STD_INPUT_HANDLE),',
  '        .hStdOutput = GetStdHandle(STD_OUTPUT_HANDLE),',
  '        .hStdError = GetStdHandle(STD_ERROR_HANDLE),',
  '    };',
  '    var pi: ProcessInformation = .{',
  '        .hProcess = null,',
  '        .hThread = null,',
  '        .dwProcessId = 0,',
  '        .dwThreadId = 0,',
  '    };',
  '',
  '    const flags = CREATE_SUSPENDED | CREATE_UNICODE_ENVIRONMENT;',
  '    const ok = CreateProcessW(null, @ptrCast(&cmd_buf), null, null, 1, flags, null, null, &si, &pi);',
  '    if (ok == 0) {',
  '        ExitProcess(GetLastError());',
  '    }',
  '',
  '    const h_proc = pi.hProcess orelse ExitProcess(1);',
  '    const h_thread = pi.hThread orelse ExitProcess(1);',
  '    var throttle: ProcessPowerThrottlingState = .{',
  '        .version = THROTTLING_CURRENT_VERSION,',
  '        .control_mask = THROTTLING_EXECUTION_SPEED | THROTTLING_IGNORE_TIMER_RES,',
  '        .state_mask = 0,',
  '    };',
  '    _ = SetProcessInformation(',
  '        h_proc,',
  '        PROCESS_POWER_THROTTLING,',
  '        @ptrCast(&throttle),',
  '        @sizeOf(ProcessPowerThrottlingState),',
  '    );',
  '    if (SetPriorityClass(h_proc, HIGH_PRIORITY_CLASS) == 0) {',
  '        _ = SetPriorityClass(h_proc, NORMAL_PRIORITY_CLASS);',
  '    }',
  '',
  '    _ = ResumeThread(h_thread);',
  '    _ = WaitForSingleObject(h_proc, INFINITE);',
  '    var exit_code: u32 = 1;',
  '    _ = GetExitCodeProcess(h_proc, &exit_code);',
  '    _ = CloseHandle(h_thread);',
  '    _ = CloseHandle(h_proc);',
  '    ExitProcess(exit_code);',
  '}',
  '',
].join('\n')

function launcherCacheKey(): string {
  return createHash('sha256').update(LAUNCHER_ZIG_SRC).digest('hex').slice(0, 12)
}

export function tryBoostSelfPriority(): void {
  if (process.platform !== 'win32' || process.env.JEX_NO_PCORE_LAUNCH === '1') {
    return
  }

  try {
    os.setPriority(0, os.constants.priority.PRIORITY_HIGH)
  } catch {
    try {
      os.setPriority(0, os.constants.priority.PRIORITY_NORMAL)
    } catch {
      // Ignore priority restriction errors from job objects or OS policies.
    }
  }
}

export function resolveBenchLauncher(rootDir: string): string | null {
  if (process.platform !== 'win32' || process.env.JEX_NO_PCORE_LAUNCH === '1') {
    return null
  }

  const hash = launcherCacheKey()
  const cacheDir = join(rootDir, '.jex', 'cache')
  const tmpDir = join(rootDir, '.jex', 'tmp')
  const outPath = join(cacheDir, `win-pcore-launch-${hash}.exe`)
  if (existsSync(outPath)) {
    return outPath
  }

  mkdirSync(cacheDir, { recursive: true })
  mkdirSync(tmpDir, { recursive: true })

  const srcPath = join(tmpDir, `win-pcore-launch-${hash}-${process.pid}.zig`)
  try {
    writeFileSync(srcPath, LAUNCHER_ZIG_SRC, 'utf8')
    const res = spawnSync(
      'zig',
      ['build-exe', srcPath, '-O', 'ReleaseFast', `-femit-bin=${outPath}`],
      {
        cwd: rootDir,
        encoding: 'utf8',
        timeout: 60000,
      },
    )
    if (res.status !== 0 || !existsSync(outPath)) {
      const detail = (res.stderr || res.stdout || `exit ${res.status}`).trim().split(/\r?\n/)[0]
      console.error(`[perf-bench] warning: failed to build p-core launcher (${detail})`)
      return null
    }
    return outPath
  } finally {
    rmSync(srcPath, { force: true })
  }
}

export function wrapBenchSpawn(
  launcher: string | null,
  cmd: string,
  args: readonly string[],
): SpawnSpec {
  if (!launcher) {
    return { cmd, args }
  }
  return { cmd: launcher, args: [cmd, ...args] }
}
