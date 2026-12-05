import { createTask } from './tasks.js'

// Reads a CSV with the header title,due_date,done and creates a task per row.
export function importCsv(text) {
  const [header, ...rows] = text.trim().split('\n')
  const columns = header.split(',')
  let imported = 0
  for (const row of rows) {
    const values = row.split(',')
    const record = Object.fromEntries(columns.map((column, index) => [column, values[index]]))
    if (!record.title) continue
    createTask(record.title, { dueDate: record.due_date || null, done: Boolean(record.done) })
    imported++
  }
  return { imported }
}
