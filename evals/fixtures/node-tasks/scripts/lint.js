// Syntax-checks every file under src/ and fails on the first error.
import { execFileSync } from 'node:child_process'
import { readdirSync } from 'node:fs'

const files = readdirSync('src', { recursive: true }).filter((file) => file.endsWith('.js'))
for (const file of files) {
  execFileSync(process.execPath, ['--check', `src/${file}`], { stdio: 'inherit' })
}
console.log(`lint: ${files.length} files, 0 errors`)
