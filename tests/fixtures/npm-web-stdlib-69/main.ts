import { runWebStdlibSuite } from './web-suite.ts'

const s = runWebStdlibSuite()
console.log('flags', s.cookieOk, s.mimeOk, s.corsOk)
console.log('cookie', s.parsedCookie)
console.log('setCookie', s.setCookie)
console.log('contentType', s.contentType)
console.log('cors_allowed', JSON.stringify(s.allowedCors))
console.log('cors_preflight', JSON.stringify(s.preflightCors))
console.log('cors_denied', JSON.stringify(s.deniedCors))
console.log('summary', s.cookieOk && s.mimeOk && s.corsOk)
