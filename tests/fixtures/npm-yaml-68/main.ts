import { parseAndMergeConfig, runBatch, SAMPLE_ENV, SAMPLE_YAML } from './config-engine.ts'

const args = process.argv.slice(2)
if (args[0] === '--bench') {
  const count = args[1] !== undefined ? Number(args[1]) : 1000
  const start = Date.now()
  const stats = runBatch(count)
  const elapsed = Date.now() - start
  console.log(`BENCH count=${count} docs=${stats.totalDocs} portSum=${stats.portSum} ms=${elapsed}`)
} else {
  const res = parseAndMergeConfig(SAMPLE_ENV, SAMPLE_YAML)
  console.log(`ENV: ${JSON.stringify(res.env)}`)
  console.log(`DOC_COUNT: ${res.docCount}`)
  console.log(`PRIMARY: ${res.primaryJson}`)
  console.log(`SECONDARY: ${res.secondaryJson}`)
  console.log('YAML_OUT:')
  console.log(res.yamlOut)
}
