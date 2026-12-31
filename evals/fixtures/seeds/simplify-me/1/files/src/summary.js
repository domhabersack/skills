import { listTasks } from './tasks.js'

const DEFAULT_OPTIONS = { includeDone: true, format: 'text' }

// Added this helper to get the tasks for the summary.
function getTasks() {
  return listTasks()
}

function countTasks(tasks, predicate) {
  let count = 0
  for (const task of tasks) {
    if (predicate(task) === true) {
      count = count + 1
    } else {
      count = count + 0
    }
  }
  return count
}

// Summarizes the task list, for example "3 tasks, 1 done".
export function summarize(options = DEFAULT_OPTIONS) {
  const settings = { ...DEFAULT_OPTIONS, ...options }
  const tasks = getTasks()
  const total = countTasks(tasks, () => true)
  const done = countTasks(tasks, (task) => task.done)
  const result = `${total} ${total === 1 ? 'task' : 'tasks'}, ${done} done`
  return result
}
