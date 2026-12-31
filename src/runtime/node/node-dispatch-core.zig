// Core built-in dispatch: process/os, path, and fs.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const FsDirObj = _zls.FsDirObj;
const FsFdTable = _zls.FsFdTable;
const FsFileHandleObj = _zls.FsFileHandleObj;
const NodeFs = _zls.NodeFs;
const NodeFs37 = _zls.NodeFs37;
const NodeFsCb = _zls.NodeFsCb;
const NodeFsExtra = _zls.NodeFsExtra;
const NodeFsHigh = _zls.NodeFsHigh;
const NodeFsWatch = _zls.NodeFsWatch;
const NodeOs = _zls.NodeOs;
const NodeOsExtra = _zls.NodeOsExtra;
const NodePath = _zls.NodePath;
const ProcessBuiltin = _zls.ProcessBuiltin;
const ProcessEvents = _zls.ProcessEvents;
const ProcessExtra = _zls.ProcessExtra;
const ProcessMore = _zls.ProcessMore;
const V = _zls.V;
const str = _zls.str;
// @jex-zls:end

pub const NodeDispatchCore = struct {
    const eq = std.mem.eql;

    pub fn callProcessOs(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "process_argv")) {
            Builtins.release(args);
            return ProcessBuiltin.getArgv();
        }
        if (comptime eq(u8, name, "process_env")) {
            Builtins.release(args);
            return ProcessBuiltin.getEnvObject();
        }

        if (comptime eq(u8, name, "process_env_get")) return ProcessBuiltin.envGet(args);
        if (comptime eq(u8, name, "process_env_set")) return ProcessBuiltin.envSet(args);
        if (comptime eq(u8, name, "process_platform")) {
            Builtins.release(args);
            return str(ProcessBuiltin.platformName());
        }
        if (comptime eq(u8, name, "process_arch")) {
            Builtins.release(args);
            return str(ProcessBuiltin.archName());
        }

        if (comptime eq(u8, name, "process_pid")) {
            Builtins.release(args);
            return ProcessBuiltin.getPid();
        }
        if (comptime eq(u8, name, "process_version")) {
            Builtins.release(args);
            return ProcessBuiltin.getVersion();
        }

        if (comptime eq(u8, name, "process_versions")) {
            Builtins.release(args);
            return ProcessBuiltin.getVersions();
        }
        if (comptime eq(u8, name, "process_execPath")) {
            Builtins.release(args);
            return ProcessBuiltin.getExecPath();
        }

        if (comptime eq(u8, name, "process_title")) {
            Builtins.release(args);
            return ProcessBuiltin.getTitle();
        }
        if (comptime eq(u8, name, "process_cwd")) return ProcessBuiltin.cwd(args);
        if (comptime eq(u8, name, "process_chdir")) return ProcessBuiltin.chdir(args);
        if (comptime eq(u8, name, "process_exit")) return ProcessBuiltin.exit(args);
        if (comptime eq(u8, name, "process_nextTick")) return ProcessBuiltin.nextTick(args);

        if (comptime eq(u8, name, "process_uptime")) return ProcessBuiltin.uptime(args);
        if (comptime eq(u8, name, "process_hrtime")) return ProcessBuiltin.hrtime(args);
        if (comptime eq(u8, name, "process_memoryUsage")) {
            return ProcessBuiltin.memoryUsage(args);
        }
        if (comptime eq(u8, name, "process_get_exitCode")) {
            Builtins.release(args);
            return ProcessExtra.getExitCode();
        }

        if (comptime eq(u8, name, "process_set_exitCode")) {
            return ProcessExtra.setExitCode(args);
        }
        if (comptime eq(u8, name, "process_cpuUsage")) return ProcessExtra.cpuUsage(args);
        if (comptime eq(u8, name, "process_resourceUsage")) {
            return ProcessExtra.resourceUsage(args);
        }
        if (comptime eq(u8, name, "process_stdin_isTTY")) {
            Builtins.release(args);
            return ProcessExtra.stdIsTty(0);
        }

        if (comptime eq(u8, name, "process_stdout_isTTY")) {
            Builtins.release(args);
            return ProcessExtra.stdIsTty(1);
        }
        if (comptime eq(u8, name, "process_stderr_isTTY")) {
            Builtins.release(args);
            return ProcessExtra.stdIsTty(2);
        }

        if (comptime eq(u8, name, "process_stdout_write")) {
            return ProcessBuiltin.writeStream(args, false);
        }
        if (comptime eq(u8, name, "process_stderr_write")) {
            return ProcessBuiltin.writeStream(args, true);
        }
        if (comptime feat.events) {
            if (ProcessEvents.call(name, args)) |res| {
                return res;
            }
        }

        if (comptime feat.proc_more) {
            if (ProcessMore.call(name, args)) |res| {
                return res;
            }
        }
        if (comptime feat.fs_os) {
            if (comptime eq(u8, name, "os_EOL")) {
                Builtins.release(args);
                return NodeOs.eol();
            }
            if (comptime eq(u8, name, "os_devNull")) {
                Builtins.release(args);
                return NodeOs.devNull();
            }
            if (comptime eq(u8, name, "os_platform")) return NodeOs.platform(args);
            if (comptime eq(u8, name, "os_arch")) return NodeOs.arch(args);
            if (comptime eq(u8, name, "os_type")) return NodeOs.osType(args);
            if (comptime eq(u8, name, "os_endianness")) return NodeOs.endianness(args);
            if (comptime eq(u8, name, "os_tmpdir")) return NodeOs.tmpdir(args);
            if (comptime eq(u8, name, "os_homedir")) return NodeOs.homedir(args);
            if (comptime eq(u8, name, "os_hostname")) return NodeOs.hostname(args);
            if (comptime eq(u8, name, "os_availableParallelism")) {
                return NodeOs.availableParallelism(args);
            }
            if (comptime eq(u8, name, "os_cpus")) return NodeOs.cpus(args);
            if (comptime eq(u8, name, "os_totalmem")) return NodeOs.totalmem(args);
            if (comptime eq(u8, name, "os_freemem")) return NodeOs.freemem(args);
            if (comptime eq(u8, name, "os_uptime")) return NodeOs.uptime(args);
            if (comptime eq(u8, name, "os_release")) return NodeOs.release(args);
            if (comptime eq(u8, name, "os_version")) return NodeOs.version(args);
            if (comptime eq(u8, name, "os_machine")) return NodeOs.machine(args);
            if (comptime eq(u8, name, "os_loadavg")) return NodeOs.loadavg(args);
            if (comptime eq(u8, name, "os_userInfo")) return NodeOs.userInfo(args);
            if (comptime eq(u8, name, "os_networkInterfaces")) {
                return NodeOsExtra.networkInterfaces(args);
            }
            if (comptime eq(u8, name, "os_getPriority")) return NodeOsExtra.getPriority(args);
            if (comptime eq(u8, name, "os_setPriority")) return NodeOsExtra.setPriority(args);
        }

        return null;
    }

    pub fn callPathMode(comptime suffix: []const u8, comptime win: bool, args: []const V) ?V {
        if (comptime !feat.fs_os) return null;
        if (comptime eq(u8, suffix, "sep")) {
            Builtins.release(args);
            return NodePath.sepStr(win);
        }
        if (comptime eq(u8, suffix, "delimiter")) {
            Builtins.release(args);
            return NodePath.delimStr(win);
        }
        if (comptime eq(u8, suffix, "isAbsolute")) return NodePath.isAbsolute(args, win);
        if (comptime eq(u8, suffix, "normalize")) return NodePath.normalize(args, win);
        if (comptime eq(u8, suffix, "join")) return NodePath.join(args, win);
        if (comptime eq(u8, suffix, "resolve")) return NodePath.resolve(args, win);
        if (comptime eq(u8, suffix, "dirname")) return NodePath.dirname(args, win);
        if (comptime eq(u8, suffix, "basename")) return NodePath.basename(args, win);
        if (comptime eq(u8, suffix, "extname")) return NodePath.extname(args, win);
        if (comptime eq(u8, suffix, "parse")) return NodePath.parse(args, win);
        if (comptime eq(u8, suffix, "format")) return NodePath.format(args, win);
        if (comptime eq(u8, suffix, "relative")) return NodePath.relative(args, win);
        if (comptime eq(u8, suffix, "toNamespacedPath")) {
            return NodePath.toNamespacedPath(args, win);
        }
        if (comptime eq(u8, suffix, "matchesGlob")) return NodePath.matchesGlob(args, win);
        return null;
    }

    pub fn callFsExtended(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "fs_openSync")) return FsFdTable.openSync(args);
        if (comptime eq(u8, name, "fs_closeSync")) return FsFdTable.closeSync(args);
        if (comptime eq(u8, name, "fs_readSync")) return FsFdTable.readSync(args);
        if (comptime eq(u8, name, "fs_writeSync")) return FsFdTable.writeSync(args);
        if (comptime eq(u8, name, "fs_readvSync")) return NodeFs37.readvSync(args);
        if (comptime eq(u8, name, "fs_writevSync")) return NodeFs37.writevSync(args);
        if (comptime eq(u8, name, "fs_mkdtempDisposableSync")) {
            return NodeFs37.mkdtempDisposableSync(args);
        }

        if (comptime eq(u8, name, "fs_fstatSync")) return FsFdTable.fstatSync(args);
        if (comptime eq(u8, name, "fs_fsyncSync")) return FsFdTable.fsyncSync(args);
        if (comptime eq(u8, name, "fs_ftruncateSync")) return FsFdTable.ftruncateSync(args);
        if (comptime eq(u8, name, "fs_futimesSync")) return FsFdTable.futimesSync(args);
        if (comptime eq(u8, name, "fs_opendirSync")) return FsDirObj.opendirSync(args);
        if (comptime eq(u8, name, "fs_cpSync")) return NodeFsHigh.cpSync(args);
        if (comptime eq(u8, name, "fs_globSync")) return NodeFsHigh.globSync(args);
        if (comptime eq(u8, name, "fs_linkSync")) return NodeFsHigh.linkSync(args);

        if (comptime eq(u8, name, "fs_statfsSync")) return NodeFsHigh.statfsSync(args);
        if (comptime feat.async_rt) {
            if (comptime eq(u8, name, "fs_watch")) return NodeFsWatch.watchSync(args);
            if (comptime eq(u8, name, "fsp_watch")) return NodeFsWatch.watchPromise(args);
            if (comptime eq(u8, name, "fs_watchFile")) return NodeFs37.watchFile(args);
            if (comptime eq(u8, name, "fs_unwatchFile")) return NodeFs37.unwatchFile(args);
            if (comptime eq(u8, name, "fs_openAsBlob")) return NodeFs37.openAsBlob(args);
            if (comptime eq(u8, name, "fsp_mkdtempDisposable")) {
                return NodeFs37.fspMkdtempDisposable(args);
            }
            if (comptime eq(u8, name, "fsp_open")) return FsFileHandleObj.fspOpen(args);
            if (comptime eq(u8, name, "fsp_opendir")) return FsDirObj.fspOpendir(args);
            if (comptime eq(u8, name, "fsp_cp")) {
                return NodeFs.wrapAsync(NodeFsHigh.cpSync(args));
            }
            if (comptime eq(u8, name, "fsp_glob")) {
                return NodeFs.wrapAsync(NodeFsHigh.globSync(args));
            }
            if (comptime eq(u8, name, "fsp_link")) {
                return NodeFs.wrapAsync(NodeFsHigh.linkSync(args));
            }
            if (comptime eq(u8, name, "fsp_statfs")) {
                return NodeFs.wrapAsync(NodeFsHigh.statfsSync(args));
            }
        }

        return null;
    }

    pub fn callFs(comptime name: []const u8, args: []const V) ?V {
        if (comptime !feat.fs_os) return null;
        if (comptime feat.async_rt) {
            if (NodeFsCb.call(name, args)) |res| {
                return res;
            }
        }
        if (callFsExtended(name, args)) |res| return res;
        if (comptime eq(u8, name, "fs_readFileSync")) return NodeFs.readFileSync(args);

        if (comptime eq(u8, name, "fs_writeFileSync")) return NodeFs.writeFileSync(args);
        if (comptime eq(u8, name, "fs_appendFileSync")) return NodeFs.appendFileSync(args);
        if (comptime eq(u8, name, "fs_existsSync")) return NodeFs.existsSync(args);
        if (comptime eq(u8, name, "fs_accessSync")) return NodeFs.accessSync(args);
        if (comptime eq(u8, name, "fs_statSync")) return NodeFs.statSync(args);
        if (comptime eq(u8, name, "fs_lstatSync")) return NodeFs.lstatSync(args);
        if (comptime eq(u8, name, "fs_readdirSync")) return NodeFs.readdirSync(args);
        if (comptime eq(u8, name, "fs_mkdirSync")) return NodeFs.mkdirSync(args);

        if (comptime eq(u8, name, "fs_mkdtempSync")) return NodeFsExtra.mkdtempSync(args);
        if (comptime eq(u8, name, "fs_unlinkSync")) return NodeFs.unlinkSync(args);
        if (comptime eq(u8, name, "fs_rmdirSync")) return NodeFs.rmdirSync(args);
        if (comptime eq(u8, name, "fs_rmSync")) return NodeFs.rmSync(args);
        if (comptime eq(u8, name, "fs_renameSync")) return NodeFs.renameSync(args);
        if (comptime eq(u8, name, "fs_copyFileSync")) return NodeFs.copyFileSync(args);
        if (comptime eq(u8, name, "fs_realpathSync")) return NodeFs.realpathSync(args);
        if (comptime eq(u8, name, "fs_symlinkSync")) return NodeFsExtra.symlinkSync(args);

        if (comptime eq(u8, name, "fs_readlinkSync")) return NodeFsExtra.readlinkSync(args);
        if (comptime eq(u8, name, "fs_truncateSync")) return NodeFsExtra.truncateSync(args);
        if (comptime eq(u8, name, "fs_chmodSync")) return NodeFsExtra.chmodSync(args);
        if (comptime eq(u8, name, "fs_utimesSync")) return NodeFsExtra.utimesSync(args);
        if (comptime feat.async_rt) {
            if (comptime eq(u8, name, "fsp_readFile")) return NodeFs37.fspReadFile(args);
            if (comptime eq(u8, name, "fsp_writeFile")) return NodeFs37.fspWriteFile(args);
            if (comptime eq(u8, name, "fsp_appendFile")) {
                return NodeFs.wrapAsync(NodeFs.appendFileSync(args));
            }
            if (comptime eq(u8, name, "fsp_access")) {
                return NodeFs.wrapAsync(NodeFs.accessSync(args));
            }
            if (comptime eq(u8, name, "fsp_stat")) return NodeFs37.fspStat(args, true);
            if (comptime eq(u8, name, "fsp_lstat")) return NodeFs37.fspStat(args, false);
            if (comptime eq(u8, name, "fsp_readdir")) {
                return NodeFs.wrapAsync(NodeFs.readdirSync(args));
            }
            if (comptime eq(u8, name, "fsp_mkdir")) {
                return NodeFs.wrapAsync(NodeFs.mkdirSync(args));
            }
            if (comptime eq(u8, name, "fsp_mkdtemp")) {
                return NodeFs.wrapAsync(NodeFsExtra.mkdtempSync(args));
            }
            if (comptime eq(u8, name, "fsp_unlink")) {
                return NodeFs.wrapAsync(NodeFs.unlinkSync(args));
            }
            if (comptime eq(u8, name, "fsp_rmdir")) {
                return NodeFs.wrapAsync(NodeFs.rmdirSync(args));
            }
            if (comptime eq(u8, name, "fsp_rm")) return NodeFs.wrapAsync(NodeFs.rmSync(args));
            if (comptime eq(u8, name, "fsp_rename")) {
                return NodeFs.wrapAsync(NodeFs.renameSync(args));
            }
            if (comptime eq(u8, name, "fsp_copyFile")) {
                return NodeFs.wrapAsync(NodeFs.copyFileSync(args));
            }
            if (comptime eq(u8, name, "fsp_realpath")) {
                return NodeFs.wrapAsync(NodeFs.realpathSync(args));
            }
            if (comptime eq(u8, name, "fsp_symlink")) {
                return NodeFs.wrapAsync(NodeFsExtra.symlinkSync(args));
            }
            if (comptime eq(u8, name, "fsp_readlink")) {
                return NodeFs.wrapAsync(NodeFsExtra.readlinkSync(args));
            }
            if (comptime eq(u8, name, "fsp_truncate")) {
                return NodeFs.wrapAsync(NodeFsExtra.truncateSync(args));
            }
            if (comptime eq(u8, name, "fsp_chmod")) {
                return NodeFs.wrapAsync(NodeFsExtra.chmodSync(args));
            }
            if (comptime eq(u8, name, "fsp_utimes")) {
                return NodeFs.wrapAsync(NodeFsExtra.utimesSync(args));
            }
        }

        return null;
    }
};
