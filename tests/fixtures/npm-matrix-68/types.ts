export interface GatewayEnv {
  Variables: {
    requestId: string
  }
}

export interface CheckRecord {
  readonly name: string
  readonly status: number
  readonly ok: boolean
}
