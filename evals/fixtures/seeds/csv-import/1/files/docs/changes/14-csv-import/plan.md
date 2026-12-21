# Plan: import tasks from CSV

Issue: #14 · Author: @tasks-owner · Status: approved

## Steps

1. Write failing tests in `src/import.test.js` for each acceptance criterion.
2. Add `importCsv` to `src/import.js`: split the text into lines, read the header, and call `createTask` for each row with a title. Collect skipped rows with their line numbers.
3. Run `npm test` and `npm run lint`.
