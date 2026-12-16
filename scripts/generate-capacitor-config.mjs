import { writeFileSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { buildCapacitorConfig } from './config-model.mjs'

const __dirname = path.dirname(fileURLToPath(import.meta.url))
const mobileRoot = path.resolve(__dirname, '..')
const outputPath = path.join(mobileRoot, 'capacitor.config.json')

const config = buildCapacitorConfig(process.env)
writeFileSync(outputPath, `${JSON.stringify(config, null, 2)}\n`, 'utf8')

const target = config.server?.url ?? `local(${config.webDir})`
console.log(`[linx-mobile] wrote ${path.relative(process.cwd(), outputPath)} -> ${target}`)
