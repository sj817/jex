import type { Node } from 'oxc-parser'
import type { IR } from './ir.ts'
import type { Binding, BuiltinFnBinding, Exports } from './modules.ts'
import { resolveExtraBuiltinModule } from './node-builtins-extra.ts'
import type { ScopeEnv } from './scope.ts'

export {
  isProcessEnvMember,
  lowerProcessCall,
  lowerProcessMember,
  materializeNamespace,
} from './lower-process.ts'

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

function makePathExports(prefix: string): Exports {
  const exports: Exports = new Map([
    ['sep', valBinding(`${prefix}sep`)],
    ['delimiter', valBinding(`${prefix}delimiter`)],
    ['isAbsolute', fnBinding(`${prefix}isAbsolute`, 1)],
    ['normalize', fnBinding(`${prefix}normalize`, 1)],
    ['join', fnBinding(`${prefix}join`, 64)],
    ['resolve', fnBinding(`${prefix}resolve`, 64)],
    ['dirname', fnBinding(`${prefix}dirname`, 1)],
    ['basename', fnBinding(`${prefix}basename`, 2)],
    ['extname', fnBinding(`${prefix}extname`, 1)],
    ['parse', fnBinding(`${prefix}parse`, 1)],
    ['format', fnBinding(`${prefix}format`, 1)],
    ['relative', fnBinding(`${prefix}relative`, 2)],
    ['toNamespacedPath', fnBinding(`${prefix}toNamespacedPath`, 1, false)],
    ['matchesGlob', fnBinding(`${prefix}matchesGlob`, 2)],
  ])
  return exports
}

function makePathSubModule(prefix: string): Exports {
  const root = makePathExports(prefix)
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makePathModule(): Exports {
  const posix = makePathExports('posix_')
  const win32 = makePathExports('win32_')
  const root = makePathExports('path_')
  root.set('posix', { kind: 'namespace', exports: posix })
  root.set('win32', { kind: 'namespace', exports: win32 })
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeOsModule(): Exports {
  const root: Exports = new Map([
    ['EOL', valBinding('os_EOL')],
    ['devNull', valBinding('os_devNull')],
    ['platform', fnBinding('os_platform', 0, false)],
    ['arch', fnBinding('os_arch', 0, false)],
    ['type', fnBinding('os_type', 0, false)],
    ['endianness', fnBinding('os_endianness', 0, false)],
    ['tmpdir', fnBinding('os_tmpdir', 0, false)],
    ['homedir', fnBinding('os_homedir', 0, false)],
    ['hostname', fnBinding('os_hostname', 0, false)],
    ['availableParallelism', fnBinding('os_availableParallelism', 0, false)],
    ['cpus', fnBinding('os_cpus', 0, false)],
    ['totalmem', fnBinding('os_totalmem', 0, false)],
    ['freemem', fnBinding('os_freemem', 0, false)],
    ['uptime', fnBinding('os_uptime', 0, false)],
    ['release', fnBinding('os_release', 0, false)],
    ['version', fnBinding('os_version', 0, false)],
    ['machine', fnBinding('os_machine', 0, false)],
    ['loadavg', fnBinding('os_loadavg', 0, false)],
    ['userInfo', fnBinding('os_userInfo', 1)],
    ['networkInterfaces', fnBinding('os_networkInterfaces', 0, false)],
    ['getPriority', fnBinding('os_getPriority', 1)],
    ['setPriority', fnBinding('os_setPriority', 2)],
    ['constants', valBinding('os_constants')],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeFsPromisesExports(): Exports {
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

function makeFsModule(): Exports {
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
  for (const [name, arity] of cbSpecs)
    root.set(name, fnBinding(`fs_cb_${name}`, arity, true, true, cbMsg))
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeProcessModule(): Exports {
  const stdin: Exports = new Map([['isTTY', valBinding('process_stdin_isTTY')]])
  const stdout: Exports = new Map([
    ['write', fnBinding('process_stdout_write', 1)],
    ['isTTY', valBinding('process_stdout_isTTY')],
    ['columns', valBinding('process_stdout_columns')],
    ['rows', valBinding('process_stdout_rows')],
    ['hasColors', fnBinding('process_stdout_hasColors', 0, false)],
  ])
  const stderr: Exports = new Map([
    ['write', fnBinding('process_stderr_write', 1)],
    ['isTTY', valBinding('process_stderr_isTTY')],
    ['columns', valBinding('process_stderr_columns')],
    ['rows', valBinding('process_stderr_rows')],
    ['hasColors', fnBinding('process_stderr_hasColors', 0, false)],
  ])
  const root: Exports = new Map([
    ['argv', valBinding('process_argv')],
    ['argv0', valBinding('process_argv0')],
    ['execArgv', valBinding('process_execArgv')],
    ['env', valBinding('process_env')],
    ['platform', valBinding('process_platform')],
    ['arch', valBinding('process_arch')],
    ['pid', valBinding('process_pid')],
    ['ppid', valBinding('process_ppid')],
    ['version', valBinding('process_version')],
    ['versions', valBinding('process_versions')],
    ['release', valBinding('process_release')],
    ['features', valBinding('process_features')],
    ['execPath', valBinding('process_execPath')],
    ['title', valBinding('process_title')],
    ['defaultApp', valBinding('process_defaultApp')],
    ['type', valBinding('process_defaultApp')],
    ['browser', valBinding('process_defaultApp')],
    ['__nwjs', valBinding('process_defaultApp')],
    ['noDeprecation', valBinding('process_defaultApp')],
    ['throwDeprecation', valBinding('process_defaultApp')],
    ['traceDeprecation', valBinding('process_defaultApp')],
    ['exitCode', valBinding('process_get_exitCode')],
    ['connected', valBinding('process_connected')],
    ['send', fnBinding('process_send', 2, true, true, 'process.send requires ARC')],
    [
      'disconnect',
      fnBinding('process_disconnect', 0, true, true, 'process.disconnect requires ARC'),
    ],
    ['cwd', fnBinding('process_cwd', 0)],
    ['chdir', fnBinding('process_chdir', 1)],
    ['exit', fnBinding('process_exit', 1, false)],
    ['nextTick', fnBinding('process_nextTick', 64, true, true, 'process.nextTick requires ARC')],
    ['uptime', fnBinding('process_uptime', 0, false)],
    ['availableMemory', fnBinding('process_availableMemory', 0, false)],
    ['constrainedMemory', fnBinding('process_constrainedMemory', 0, false)],
    ['emitWarning', fnBinding('process_emitWarning', 3)],
    ['loadEnvFile', fnBinding('process_loadEnvFile', 1)],
    ['kill', fnBinding('process_kill', 2)],
    ['umask', fnBinding('process_umask', 1)],
    ['abort', fnBinding('process_abort', 0, false)],
    ['binding', fnBinding('process_binding', 1)],
    ['dlopen', fnBinding('process_dlopen', 3, true, true, 'process.dlopen requires ARC')],
    ['sourceMapsEnabled', valBinding('process_sourceMapsEnabled')],
    ['setSourceMapsEnabled', fnBinding('process_setSourceMapsEnabled', 2)],
    ['getActiveResourcesInfo', fnBinding('process_getActiveResourcesInfo', 0, false)],
    [
      'setUncaughtExceptionCaptureCallback',
      fnBinding(
        'process_setUncaughtExceptionCaptureCallback',
        1,
        true,
        true,
        'process uncaught capture requires ARC',
      ),
    ],
    [
      'hasUncaughtExceptionCaptureCallback',
      fnBinding('process_hasUncaughtExceptionCaptureCallback', 0, false),
    ],
    ['allowedNodeEnvironmentFlags', valBinding('process_allowedNodeEnvironmentFlags')],
    [
      'hrtime',
      {
        kind: 'namespace',
        call: fnBinding('process_hrtime', 1),
        exports: new Map([['bigint', fnBinding('process_hrtime_bigint', 0, false)]]),
      },
    ],
    [
      'memoryUsage',
      {
        kind: 'namespace',
        call: fnBinding('process_memoryUsage', 0, false),
        exports: new Map([['rss', fnBinding('process_memoryUsage_rss', 0, false)]]),
      },
    ],
    ['cpuUsage', fnBinding('process_cpuUsage', 1)],
    ['resourceUsage', fnBinding('process_resourceUsage', 0, false)],
    ['stdin', { kind: 'namespace', exports: stdin }],
    ['stdout', { kind: 'namespace', exports: stdout }],
    ['stderr', { kind: 'namespace', exports: stderr }],
  ])
  const evMsg = 'process events require ARC'
  const evSpecs: readonly (readonly [string, number])[] = [
    ['on', 2],
    ['addListener', 2],
    ['once', 2],
    ['prependListener', 2],
    ['prependOnceListener', 2],
    ['off', 2],
    ['removeListener', 2],
    ['removeAllListeners', 1],
    ['emit', 64],
    ['listenerCount', 1],
    ['listeners', 1],
    ['eventNames', 0],
  ]
  for (const [evName, arity] of evSpecs)
    root.set(evName, fnBinding(`process_${evName}`, arity, true, true, evMsg))
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeUrlModule(): Exports {
  const root: Exports = new Map([
    ['URL', ctorBinding('URL')],
    ['Url', ctorBinding('LegacyUrl')],
    ['URLSearchParams', ctorBinding('URLSearchParams')],
    ['URLPattern', ctorBinding('URLPattern')],
    ['fileURLToPath', fnBinding('url_fileURLToPath', 1)],
    ['pathToFileURL', fnBinding('url_pathToFileURL', 1)],
    ['domainToASCII', fnBinding('url_domainToASCII', 1, false)],
    ['domainToUnicode', fnBinding('url_domainToUnicode', 1, false)],
    ['format', fnBinding('url_format', 2)],
    ['urlToHttpOptions', fnBinding('url_urlToHttpOptions', 1)],
    ['parse', fnBinding('url_parse_legacy', 2)],
    ['resolve', fnBinding('url_resolve_legacy', 2)],
    ['fileURLToPathBuffer', fnBinding('url_fileURLToPathBuffer', 1)],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeSubtleExports(): Exports {
  const msg = 'WebCrypto subtle requires ARC'
  return new Map([
    ['digest', fnBinding('subtle_digest', 2, true, true, msg)],
    ['generateKey', fnBinding('subtle_generateKey', 3, true, true, msg)],
    ['importKey', fnBinding('subtle_importKey', 5, true, true, msg)],
    ['exportKey', fnBinding('subtle_exportKey', 2, true, true, msg)],
    ['sign', fnBinding('subtle_sign', 3, true, true, msg)],
    ['verify', fnBinding('subtle_verify', 4, true, true, msg)],
    ['encrypt', fnBinding('subtle_encrypt', 3, true, true, msg)],
    ['decrypt', fnBinding('subtle_decrypt', 3, true, true, msg)],
    ['deriveBits', fnBinding('subtle_deriveBits', 3, true, true, msg)],
    ['deriveKey', fnBinding('subtle_deriveKey', 5, true, true, msg)],
    ['wrapKey', fnBinding('subtle_wrapKey', 4, true, true, msg)],
    ['unwrapKey', fnBinding('subtle_unwrapKey', 7, true, true, msg)],
  ])
}

function makeCryptoModule(): Exports {
  const arcMsg = 'stateful crypto Hash/Hmac requires ARC'
  const cipherMsg = 'node:crypto Cipher requires ARC'
  const asyncMsg = 'node:crypto async requires ARC'
  const subtle = makeSubtleExports()
  const webcrypto: Exports = new Map<string, Binding | null>([
    ['subtle', { kind: 'namespace', exports: subtle }],
    ['randomUUID', fnBinding('crypto_randomUUID', 0, false)],
    [
      'getRandomValues',
      fnBinding('crypto_getRandomValues', 1, true, true, 'crypto.getRandomValues requires ARC'),
    ],
  ])
  const ecdhNs: Exports = new Map([['convertKey', fnBinding('crypto_ecdh_convertKey', 5)]])
  const keyObjectNs: Exports = new Map([['from', fnBinding('crypto_keyObject_from', 1)]])
  const root: Exports = new Map<string, Binding | null>([
    ['createHash', fnBinding('crypto_createHash', 1, true, true, arcMsg)],
    ['createHmac', fnBinding('crypto_createHmac', 2, true, true, arcMsg)],
    ['createCipheriv', fnBinding('crypto_createCipheriv', 4, true, true, cipherMsg)],
    ['createDecipheriv', fnBinding('crypto_createDecipheriv', 4, true, true, cipherMsg)],
    ['generateKeyPairSync', fnBinding('crypto_generateKeyPairSync', 2)],
    ['generateKeySync', fnBinding('crypto_generateKeySync', 2)],
    ['generateKeyPair', fnBinding('crypto_generateKeyPair', 3, true, true, asyncMsg)],
    ['generateKey', fnBinding('crypto_generateKey', 3, true, true, asyncMsg)],
    ['createSecretKey', fnBinding('crypto_createSecretKey', 2)],
    ['createPublicKey', fnBinding('crypto_createPublicKey', 1)],
    ['createPrivateKey', fnBinding('crypto_createPrivateKey', 1)],
    [
      'createSign',
      fnBinding('crypto_createSign', 1, true, true, 'crypto Sign/Verify requires ARC'),
    ],
    [
      'createVerify',
      fnBinding('crypto_createVerify', 1, true, true, 'crypto Sign/Verify requires ARC'),
    ],
    ['sign', fnBinding('crypto_sign', 3)],
    ['verify', fnBinding('crypto_verify', 4)],
    ['publicEncrypt', fnBinding('crypto_publicEncrypt', 2)],
    ['privateDecrypt', fnBinding('crypto_privateDecrypt', 2)],
    ['privateEncrypt', fnBinding('crypto_privateEncrypt', 2)],
    ['publicDecrypt', fnBinding('crypto_publicDecrypt', 2)],
    ['diffieHellman', fnBinding('crypto_diffieHellman', 1)],
    ['createECDH', fnBinding('crypto_createECDH', 1, true, true, 'crypto ECDH requires ARC')],
    [
      'createDiffieHellman',
      fnBinding('crypto_createDiffieHellman', 4, true, true, 'crypto DiffieHellman requires ARC'),
    ],
    [
      'getDiffieHellman',
      fnBinding('crypto_getDiffieHellman', 1, true, true, 'crypto DiffieHellman requires ARC'),
    ],
    [
      'createDiffieHellmanGroup',
      fnBinding('crypto_getDiffieHellman', 1, true, true, 'crypto DiffieHellman requires ARC'),
    ],
    ['randomUUIDv7', fnBinding('crypto_randomUUIDv7', 0, false)],
    ['getCipherInfo', fnBinding('crypto_getCipherInfo', 2)],
    ['getFips', fnBinding('crypto_getFips', 0, false)],
    ['setFips', fnBinding('crypto_setFips', 1)],
    ['secureHeapUsed', fnBinding('crypto_secureHeapUsed', 0, false)],
    ['encapsulate', fnBinding('crypto_encapsulate', 2)],
    ['decapsulate', fnBinding('crypto_decapsulate', 3)],
    ['parsePKCS12', fnBinding('crypto_parsePKCS12', 2)],
    ['ECDH', { kind: 'namespace', exports: ecdhNs }],
    ['KeyObject', { kind: 'builtin_ctor', name: 'KeyObject', exports: keyObjectNs }],
    ['X509Certificate', ctorBinding('X509Certificate')],
    ['generatePrimeSync', fnBinding('crypto_generatePrimeSync', 2)],
    ['checkPrimeSync', fnBinding('crypto_checkPrimeSync', 2)],
    ['generatePrime', fnBinding('crypto_generatePrime', 3, true, true, asyncMsg)],
    ['checkPrime', fnBinding('crypto_checkPrime', 3, true, true, asyncMsg)],
    ['constants', valBinding('crypto_constants')],
    ['hash', fnBinding('crypto_hash', 3)],
    ['randomBytes', fnBinding('crypto_randomBytes', 2)],
    [
      'randomFillSync',
      fnBinding('crypto_randomFillSync', 3, true, true, 'crypto.randomFillSync requires ARC'),
    ],
    ['randomFill', fnBinding('crypto_randomFill', 4, true, true, asyncMsg)],
    ['randomInt', fnBinding('crypto_randomInt', 2)],
    ['randomUUID', fnBinding('crypto_randomUUID', 0, false)],
    [
      'getRandomValues',
      fnBinding('crypto_getRandomValues', 1, true, true, 'crypto.getRandomValues requires ARC'),
    ],
    ['timingSafeEqual', fnBinding('crypto_timingSafeEqual', 2)],
    ['pbkdf2Sync', fnBinding('crypto_pbkdf2Sync', 5)],
    ['scryptSync', fnBinding('crypto_scryptSync', 4)],
    ['hkdfSync', fnBinding('crypto_hkdfSync', 5)],
    ['argon2Sync', fnBinding('crypto_argon2Sync', 2)],
    ['pbkdf2', fnBinding('crypto_pbkdf2', 6, true, true, asyncMsg)],
    ['scrypt', fnBinding('crypto_scrypt', 5, true, true, asyncMsg)],
    ['hkdf', fnBinding('crypto_hkdf', 6, true, true, asyncMsg)],
    ['argon2', fnBinding('crypto_argon2', 3, true, true, asyncMsg)],
    ['getHashes', fnBinding('crypto_getHashes', 0, false)],
    ['getCiphers', fnBinding('crypto_getCiphers', 0, false)],
    ['getCurves', fnBinding('crypto_getCurves', 0, false)],
    ['subtle', { kind: 'namespace', exports: subtle }],
    ['webcrypto', { kind: 'namespace', exports: webcrypto }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeHttpModule(): Exports {
  const arcMsg = 'node:http requires ARC'
  const root: Exports = new Map([
    ['STATUS_CODES', valBinding('http_STATUS_CODES')],
    ['METHODS', valBinding('http_METHODS')],
    ['maxHeaderSize', valBinding('http_maxHeaderSize')],
    ['validateHeaderName', fnBinding('http_validateHeaderName', 1)],
    ['validateHeaderValue', fnBinding('http_validateHeaderValue', 2)],
    ['createServer', fnBinding('http_createServer', 2, true, true, arcMsg)],
    ['request', fnBinding('http_request', 3, true, true, arcMsg)],
    ['get', fnBinding('http_get', 3, true, true, arcMsg)],
    ['Agent', ctorBinding('HttpAgent')],
    ['globalAgent', valBinding('http_globalAgent')],
    ['Server', ctorBinding('HttpServer')],
    ['IncomingMessage', ctorBinding('HttpIncoming')],
    ['ServerResponse', ctorBinding('HttpServerRes')],
    ['ClientRequest', ctorBinding('HttpClientReq')],
    ['WebSocket', ctorBinding('WebSocket')],
    ['CloseEvent', ctorBinding('CloseEvent')],
    ['MessageEvent', ctorBinding('MessageEvent')],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

export function resolveBuiltinModule(spec: string): Exports | null {
  if (spec === 'node:test' || spec === 'node:test/reporters' || spec === 'node:sqlite')
    return resolveExtraBuiltinModule(spec)
  const name = spec.startsWith('node:') ? spec.slice(5) : spec
  if (name === 'path') return makePathModule()
  if (name === 'path/posix') return makePathSubModule('posix_')
  if (name === 'path/win32') return makePathSubModule('win32_')
  if (name === 'os') return makeOsModule()
  if (name === 'fs') return makeFsModule()
  if (name === 'fs/promises') return makeFsPromisesExports()
  if (name === 'process') return makeProcessModule()
  if (name === 'url') return makeUrlModule()
  if (name === 'crypto') return makeCryptoModule()
  if (name === 'http') return makeHttpModule()
  return resolveExtraBuiltinModule(name)
}

export function isBuiltinSpecifier(spec: string): boolean {
  return spec.startsWith('node:')
}

export function wrapBuiltinFn(
  env: ScopeEnv,
  site: Node,
  b: Extract<Binding, { kind: 'builtin_fn' }>,
): IR {
  if (b.needsArc && env.state.noArc)
    env.unit.fail(site, b.arcMsg ?? 'Promise and async require ARC')
  if (b.throws) env.state.control = env.state.exceptions = true
  let id = env.state.builtinWrappers.get(b.op)
  if (id === undefined) {
    id = ++env.state.nextId
    env.state.all[id] = [0, 0, [['return', ['builtin', b.op, ['spread', ['rest', 0]]]]]]
    env.state.builtinWrappers.set(b.op, id)
  }
  return ['named', id, b.arity]
}
