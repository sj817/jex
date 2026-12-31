import YAML from 'yaml'
import { type EnvRecord, parseEnv } from './dotenv-lite.ts'

export interface MergeResult {
  env: EnvRecord
  primaryJson: string
  secondaryJson: string
  yamlOut: string
  docCount: number
}

export const SAMPLE_ENV = [
  '# Cloud-native runtime overrides',
  'APP_NAME=cloud-api',
  'PORT=8080',
  'DEBUG=true',
  'GREETING="hello\nworld"',
  "SINGLE='raw\nvalue'",
  'export REGION=ap-east-1',
  'PORT=9090 # override previous value',
  'MULTILINE="line-a',
  'line-b"',
].join('\n')

export const SAMPLE_YAML = [
  'defaults: &base',
  '  retries: 3',
  '  enabled: true',
  '  note: null',
  'service:',
  '  <<: *base',
  '  name: placeholder',
  '  port: 8080',
  '  debug: false',
  '  region: us-west-2',
  '  desc: |',
  '    line one',
  '    line two',
  '  summary: >',
  '    folded one',
  '    folded two',
  '  ports:',
  '    - 80',
  '    - 443',
  '---',
  'apiVersion: v1',
  'kind: ConfigMap',
  'metadata:',
  '  name: cloud-api-cfg',
  'data:',
  '  APP_MODE: production',
  '  MAX_CONN: "1024"',
].join('\n')

export function parseAndMergeConfig(envText: string, yamlText: string): MergeResult {
  const env = parseEnv(envText)
  const docs = YAML.parseAllDocuments(yamlText, { merge: true })
  const firstDoc = docs[0]
  const secondDoc = docs[1]
  const first = firstDoc.toJS() as Record<string, Record<string, unknown>>
  const second = secondDoc.toJS() as Record<string, unknown>

  const service = first.service
  service.name = env.APP_NAME ?? String(service.name)
  service.port = env.PORT !== undefined ? Number(env.PORT) : Number(service.port)
  service.debug = env.DEBUG === 'true'
  service.region = env.REGION ?? String(service.region)
  service.greeting = env.GREETING ?? ''
  service.single = env.SINGLE ?? ''

  const yamlOut = YAML.stringify({
    service: {
      name: service.name,
      port: service.port,
      debug: service.debug,
      region: service.region,
      ports: [80, 443],
    },
  }).trimEnd()

  return {
    env,
    primaryJson: JSON.stringify(first),
    secondaryJson: JSON.stringify(second),
    yamlOut,
    docCount: docs.length,
  }
}

export function runBatch(iterations: number): { totalDocs: number; portSum: number } {
  let totalDocs = 0
  let portSum = 0
  for (let i = 0; i < iterations; i++) {
    const env = parseEnv(SAMPLE_ENV)
    const docs = YAML.parseAllDocuments(SAMPLE_YAML, { merge: true })
    totalDocs += docs.length
    const p = Number(env.PORT ?? '0')
    portSum += p + (i % 3)
  }
  return { totalDocs, portSum }
}
