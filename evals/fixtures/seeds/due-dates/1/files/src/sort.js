export function sortByDueDate(tasks) {
  return [...tasks].sort((a, b) => (a.dueDate ?? 0) - (b.dueDate ?? 0))
}
