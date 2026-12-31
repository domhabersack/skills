# tasks

Plain Node.js (ES modules), no dependencies. Tests use `node:test` and sit next to the code as `*.test.js`.

## Commands

- Build: none.
- `npm test`: unit tests (`node --test`)
- `npm run lint`: syntax check of `src/`

## Verifying your work

Run the tests and lint before calling a change done, and show their output. A healthy run ends like this:

```
$ npm test
ℹ tests 5
ℹ pass 5
ℹ fail 0

$ npm run lint
lint: 5 files, 0 errors
```

The counts grow as tests and files are added; `fail 0` and `0 errors` are what matter.
