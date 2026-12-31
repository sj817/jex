export interface AppConfig {
  readonly port: number
  readonly dbPath: string
  readonly jwtSecret: string
  readonly jwtTtlSeconds: number
  readonly defaultLimit: number
  readonly maxLimit: number
  readonly runtimeHeader: string
}

export const DEFAULT_CONFIG: AppConfig = {
  port: 0,
  dbPath: ':memory:',
  jwtSecret: 'jex-hono-conduit-67-dev-secret-key',
  jwtTtlSeconds: 3600,
  defaultLimit: 20,
  maxLimit: 100,
  runtimeHeader: 'jex-hono-conduit',
}
