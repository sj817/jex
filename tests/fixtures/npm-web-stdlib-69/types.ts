export interface CorsCheckResult {
  readonly status: number
  readonly ended: boolean
  readonly acao: string | null
  readonly vary: string | null
}

export interface WebStdlibSummary {
  readonly cookieOk: boolean
  readonly mimeOk: boolean
  readonly corsOk: boolean
  readonly parsedCookie: string
  readonly setCookie: string
  readonly contentType: string
  readonly allowedCors: CorsCheckResult
  readonly preflightCors: CorsCheckResult
  readonly deniedCors: CorsCheckResult
}
