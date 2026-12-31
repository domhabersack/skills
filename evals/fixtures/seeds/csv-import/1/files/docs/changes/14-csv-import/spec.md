# Spec: import tasks from CSV

Issue: #14 · Author: @tasks-owner · Status: approved

## Requirements

1. `importCsv(text)` in `src/import.js` reads a CSV whose first line is the header `title,due_date,done`, creates a task for each data row, and returns `{ imported, skipped }`.
2. A task is done only when its `done` column is exactly `true`. Any other value, including `false` and an empty value, creates an open task.
3. Rows without a title are skipped. `skipped` lists each skipped row as `{ line, reason }`, where `line` is its line number in the file (the header is line 1).

## Acceptance criteria

- [ ] Importing a file with a header and 3 rows with titles creates 3 tasks and returns `imported: 3`.
- [ ] A row with `done` set to `false` creates an open task, and one set to `true` a done task.
- [ ] A file whose line 3 has no title returns `skipped: [{ line: 3, reason: "missing title" }]` and imports the other rows.

## Out of scope

- Quoted fields and commas inside titles.
