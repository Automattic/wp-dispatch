# Dispatch counter

Dispatch's own download counter and anonymous usage counts: Spacefast Workers in `functions/` on the Space's database, a private counts page (`index.html`, `counts.js`), and `sf.jsonc` with the daily cleanup.

How it works, what it stores and how to turn it on: [docs/usage-counts.md](../docs/usage-counts.md). The list of events is `events.json`.

```bash
node --test 'counter/test/*.test.mjs'
node counter/dev/server.mjs --sample
```
