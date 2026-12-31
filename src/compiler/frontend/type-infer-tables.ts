import { words } from '../midend/ir.ts'

export const numBuiltins = words(
  'date_now date_UTC date_parse perf_now perf_timeOrigin buffer_byteLength buffer_compare buffer_poolSize buffer_kMaxLength buffer_kStringMaxLength global_Number global_parseInt number_parseInt global_parseFloat number_parseFloat process_pid process_uptime os_totalmem os_freemem os_uptime os_availableParallelism net_isIP zlib_crc32 wt_threadId',
)

export const boolBuiltins = words(
  'global_Boolean global_isNaN global_isFinite number_isNaN number_isFinite number_isInteger number_isSafeInteger object_hasOwn object_is object_isFrozen object_isSealed object_isExtensible buffer_isBuffer buffer_isEncoding buffer_isAscii buffer_isUtf8 arraybuffer_isView json_isRawJSON error_isError url_canParse fs_existsSync path_isAbsolute posix_isAbsolute win32_isAbsolute path_matchesGlob posix_matchesGlob win32_matchesGlob net_isIPv4 net_isIPv6 net_blocklist_isBlockList mod_isBuiltin tty_isatty wt_isMainThread util_isDeepStrictEqual crypto_timingSafeEqual dc_hasSubscribers',
)

export const strBuiltins = words('global_String string_fromCharCode string_fromCodePoint')
export const strNumMethods = words('charCodeAt indexOf lastIndexOf search localeCompare')
export const strBoolMethods = words('startsWith endsWith includes isWellFormed')

export const strStrMethods = words(
  'repeat slice substring substr trim trimStart trimEnd trimLeft trimRight toLowerCase toUpperCase toLocaleLowerCase toLocaleUpperCase concat charAt padStart padEnd replace replaceAll toString valueOf toWellFormed normalize',
)

export const boolOps = words(
  '! == != === !== < <= > >= in delete instance isArray hasPriv isError isDomException isEventTarget isObjectInstance isBuffer isTextEncoder isTextDecoder isEvent isCustomEvent isBlob isFile isCryptoKey isErrorNamed isKind isTypedArray isStream isWebStream isTagged',
)

export const stepOtherOps = words('stepGlobal stepCell stepField stepPriv')
export const singleExprStmts = words('return throw discard globalInit globalSet')
export const multiExprStmts = words('write define defineOwn setPriv')
