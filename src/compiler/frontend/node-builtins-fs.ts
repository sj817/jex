import type { Binding, BuiltinFnBinding, Exports } from './modules.ts'

function fnBinding(
  op: string,

  arity: number,
  throws = true,
  needsArc = false,
  arcMsg?: string,
): BuiltinFnBinding {
  return { kind: 'builtin_fn', op, arity, throws, needsArc, arcMsg }
}

function valBinding(op: string): Binding {
  return { kind: 'builtin_val', op }
}

function ctorBinding(name: string): Binding {
  return { kind: 'builtin_ctor', name }
}

export function makeFsPromisesExports(): Exports {
  const root: Exports = new Map([
    ['readFile', fnBinding('fsp_readFile', 2, true, true)],
    ['writeFile', fnBinding('fsp_writeFile', 3, true, true)],
    ['appendFile', fnBinding('fsp_appendFile', 3, true, true)],
    ['access', fnBinding('fsp_access', 2, true, true)],
    ['stat', fnBinding('fsp_stat', 1, true, true)],
    ['lstat', fnBinding('fsp_lstat', 1, true, true)],
    ['readdir', fnBinding('fsp_readdir', 2, true, true)],
    ['mkdir', fnBinding('fsp_mkdir', 2, true, true)],
    ['mkdtemp', fnBinding('fsp_mkdtemp', 2, true, true)],
    ['unlink', fnBinding('fsp_unlink', 1, true, true)],
    ['rmdir', fnBinding('fsp_rmdir', 2, true, true)],
    ['rm', fnBinding('fsp_rm', 2, true, true)],
    ['rename', fnBinding('fsp_rename', 2, true, true)],
    ['copyFile', fnBinding('fsp_copyFile', 2, true, true)],
    ['realpath', fnBinding('fsp_realpath', 1, true, true)],
    ['symlink', fnBinding('fsp_symlink', 3, true, true)],
    ['readlink', fnBinding('fsp_readlink', 2, true, true)],
    ['truncate', fnBinding('fsp_truncate', 2, true, true)],
    ['chmod', fnBinding('fsp_chmod', 2, true, true)],
    ['chown', fnBinding('fsp_chown', 3, true, true)],
    ['lchown', fnBinding('fsp_lchown', 3, true, true)],
    ['utimes', fnBinding('fsp_utimes', 3, true, true)],
    ['lutimes', fnBinding('fsp_lutimes', 3, true, true)],
    ['open', fnBinding('fsp_open', 3, true, true)],
    ['opendir', fnBinding('fsp_opendir', 2, true, true)],
    ['cp', fnBinding('fsp_cp', 3, true, true)],
    ['glob', fnBinding('fsp_glob', 2, true, true)],
    ['link', fnBinding('fsp_link', 2, true, true)],
    ['statfs', fnBinding('fsp_statfs', 2, true, true)],
    ['watch', fnBinding('fsp_watch', 2, true, true, 'fs.promises.watch requires ARC')],
    [
      'mkdtempDisposable',
      fnBinding(
        'fsp_mkdtempDisposable',
        2,
        true,
        true,
        'fs.promises.mkdtempDisposable requires ARC',
      ),
    ],
    ['constants', valBinding('fs_constants')],
  ])
  root.set('default', { kind: 'namespace', exports: root })

  return root
}

export function makeFsModule(): Exports {
  const promises = makeFsPromisesExports()

  const root: Exports = new Map([
    ['readFileSync', fnBinding('fs_readFileSync', 2)],
    ['writeFileSync', fnBinding('fs_writeFileSync', 3)],
    ['appendFileSync', fnBinding('fs_appendFileSync', 3)],
    ['existsSync', fnBinding('fs_existsSync', 1, false)],
    ['accessSync', fnBinding('fs_accessSync', 2)],
    ['statSync', fnBinding('fs_statSync', 1)],
    ['lstatSync', fnBinding('fs_lstatSync', 1)],
    ['readdirSync', fnBinding('fs_readdirSync', 2)],
    ['mkdirSync', fnBinding('fs_mkdirSync', 2)],
    ['mkdtempSync', fnBinding('fs_mkdtempSync', 2)],
    ['unlinkSync', fnBinding('fs_unlinkSync', 1)],
    ['rmdirSync', fnBinding('fs_rmdirSync', 2)],
    ['rmSync', fnBinding('fs_rmSync', 2)],
    ['renameSync', fnBinding('fs_renameSync', 2)],
    ['copyFileSync', fnBinding('fs_copyFileSync', 2)],
    ['realpathSync', fnBinding('fs_realpathSync', 1)],
    ['symlinkSync', fnBinding('fs_symlinkSync', 3)],
    ['readlinkSync', fnBinding('fs_readlinkSync', 2)],
    ['truncateSync', fnBinding('fs_truncateSync', 2)],
    ['chmodSync', fnBinding('fs_chmodSync', 2)],
    ['chownSync', fnBinding('fs_chownSync', 3)],
    ['lchownSync', fnBinding('fs_lchownSync', 3)],
    ['utimesSync', fnBinding('fs_utimesSync', 3)],
    ['lutimesSync', fnBinding('fs_lutimesSync', 3)],
    ['openSync', fnBinding('fs_openSync', 3)],
    ['closeSync', fnBinding('fs_closeSync', 1)],
    ['readSync', fnBinding('fs_readSync', 5, true, true, 'fs.readSync requires ARC')],
    ['writeSync', fnBinding('fs_writeSync', 5)],
    ['readvSync', fnBinding('fs_readvSync', 3, true, true, 'fs.readvSync requires ARC')],
    ['writevSync', fnBinding('fs_writevSync', 3)],
    ['fstatSync', fnBinding('fs_fstatSync', 1)],
    ['fsyncSync', fnBinding('fs_fsyncSync', 1)],
    ['fdatasyncSync', fnBinding('fs_fdatasyncSync', 1)],
    ['fchmodSync', fnBinding('fs_fchmodSync', 2)],
    ['fchownSync', fnBinding('fs_fchownSync', 3)],
    ['ftruncateSync', fnBinding('fs_ftruncateSync', 2)],
    ['futimesSync', fnBinding('fs_futimesSync', 3)],
    ['Stats', ctorBinding('FsStats')],
    ['Dirent', ctorBinding('FsDirent')],
    ['Dir', ctorBinding('FsDir')],
    ['ReadStream', ctorBinding('FsReadStream')],
    ['WriteStream', ctorBinding('FsWriteStream')],
    ['opendirSync', fnBinding('fs_opendirSync', 2, true, true, 'fs.opendirSync requires ARC')],
    ['cpSync', fnBinding('fs_cpSync', 3)],
    ['globSync', fnBinding('fs_globSync', 2)],
    ['linkSync', fnBinding('fs_linkSync', 2)],
    ['statfsSync', fnBinding('fs_statfsSync', 2)],
    ['mkdtempDisposableSync', fnBinding('fs_mkdtempDisposableSync', 2)],
    ['openAsBlob', fnBinding('fs_openAsBlob', 2, true, true, 'fs.openAsBlob requires ARC')],
    [
      'createReadStream',
      fnBinding('fs_createReadStream', 2, true, true, 'node:stream requires ARC'),
    ],
    [
      'createWriteStream',
      fnBinding('fs_createWriteStream', 2, true, true, 'node:stream requires ARC'),
    ],
    ['watch', fnBinding('fs_watch', 3, true, true, 'fs.watch requires ARC')],
    ['watchFile', fnBinding('fs_watchFile', 3, true, true, 'fs.watchFile requires ARC')],
    ['unwatchFile', fnBinding('fs_unwatchFile', 2, true, true, 'fs.watchFile requires ARC')],
    ['promises', { kind: 'namespace', exports: promises }],
    ['constants', valBinding('fs_constants')],
  ])

  const cbMsg = 'callback fs APIs require ARC'

  const cbSpecs: readonly (readonly [string, number])[] = [
    ['readFile', 3],
    ['writeFile', 4],
    ['appendFile', 4],
    ['access', 3],
    ['stat', 3],
    ['lstat', 3],
    ['readdir', 3],
    ['mkdir', 3],
    ['mkdtemp', 3],
    ['unlink', 2],
    ['rmdir', 3],
    ['rm', 3],
    ['rename', 3],
    ['copyFile', 4],
    ['realpath', 3],
    ['symlink', 4],
    ['readlink', 3],
    ['truncate', 3],
    ['chmod', 3],
    ['utimes', 4],
    ['open', 4],
    ['close', 2],
    ['read', 6],
    ['write', 6],
    ['fstat', 3],
    ['fsync', 2],
    ['ftruncate', 3],
    ['futimes', 4],
    ['opendir', 3],
    ['cp', 4],
    ['link', 3],
    ['statfs', 3],
    ['fchmod', 3],
    ['fdatasync', 2],
    ['chown', 4],
    ['fchown', 4],
    ['lchown', 4],
    ['lutimes', 4],
    ['readv', 4],
    ['writev', 4],
    ['glob', 3],
    ['exists', 2],
  ]

  for (const [name, arity] of cbSpecs) {
    root.set(name, fnBinding(`fs_cb_${name}`, arity, true, true, cbMsg))
  }

  root.set('default', { kind: 'namespace', exports: root })

  return root
}
