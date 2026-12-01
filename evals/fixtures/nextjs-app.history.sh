# The history of the nextjs-app fixture, sourced by stage.sh. A plain,
# non-conventional history, so the eval shows whether conventions come from the
# skill rather than from copying the log.
commit "Initial commit" package.json .gitignore README.md CLAUDE.md vitest.config.ts
commit "Add date parsing" src/lib/dates.ts src/lib/dates.test.ts
commit "Add tasks API" src/config.ts src/lib/tasks.ts src/lib/redis.ts src/lib/rate-limit.ts src/lib/rate-limit.test.ts app/api
commit "Task list, header and pricing" components src/lib/throttle.ts
commit "Recurring tasks, import and settings" src/lib/recurrence.ts app/import app/settings
commit "Old migrations + review policy" scripts REVIEW.md
commit "Write up csv import" docs
