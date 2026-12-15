# CLAUDE.md

Project guidance for Claude Code working in the openclaw-skills repo.

## Project overview

OpenClaw skills give AI agents permanent memory and on-chain identity on the Autonomys Network. The repo contains two complementary skills:

- **auto-memory** — permanent decentralized storage via the Autonomys Auto Drive API. Stores files and builds linked-list memory chains of CIDs.
- **auto-respawn** — on-chain identity and memory anchoring. Manages wallets, token balances, cross-domain bridges, and writes head CIDs to the MemoryChain smart contract.

Together they form the **resurrection loop**: auto-memory saves what matters, auto-respawn anchors the pointer on-chain, and a new agent instance can recover everything from the chain.

> **Note:** `auto-drive` is the former name of `auto-memory`. The old directory is preserved for backward compatibility but is no longer maintained.

## Repo structure

```
autonomys/
├── auto-memory/         # Shell scripts — permanent storage and memory chains
│   ├── SKILL.md         # Skill interface definition
│   ├── scripts/         # Shell scripts (upload, download, save-memory, recall-chain)
│   │   └── _lib.sh      # Shared library sourced by other scripts (not run directly)
│   └── references/      # API and network reference docs
├── auto-drive/          # ⚠️ Deprecated — renamed to auto-memory
└── auto-respawn/        # TypeScript — on-chain identity and memory anchoring
    ├── SKILL.md         # Skill interface definition
    ├── auto-respawn.ts  # CLI entry point
    ├── lib/             # Core modules (wallet, evm, balance, transfer, xdm, etc.)
    ├── references/      # Command and network reference docs
    ├── eslint.config.js # ESLint flat config with typescript-eslint
    ├── tsconfig.json    # TypeScript config (strict, ES2022)
    └── package.json     # Dependencies and scripts
```

Each skill has a `SKILL.md` defining its interface, installation steps, and usage instructions for agents.

## Development commands

### auto-respawn (TypeScript)

All commands run from `autonomys/auto-respawn/`:

```bash
npm ci                 # Install dependencies from the committed lockfile
npm run typecheck      # tsc --noEmit
npm run lint           # eslint .
npm test               # vitest run (unit tests)
node --import tsx auto-respawn.ts <command>  # Run the CLI (tsx from the local node_modules, never fetched)
```

### auto-memory (shell scripts)

Scripts live in `autonomys/auto-memory/scripts/`. Lint with:

```bash
shellcheck -x -S warning autonomys/auto-memory/scripts/<script>.sh
```

`_lib.sh` is a library sourced by the other scripts, not run directly, but lint it directly too: shellcheck never reports problems inside a file it follows with `-x`. The other scripts use `# shellcheck source=SCRIPTDIR/_lib.sh` so `-x` finds it from any working directory and knows what it defines. In `_lib.sh`, variables that only the sourcing scripts read carry a per-line `# shellcheck disable=SC2034`.

## CI pipeline

GitHub Actions runs on PRs and pushes to `main` (`.github/workflows/ci.yml`):

- **TypeScript type check, lint & test** — `tsc --noEmit`, `eslint .`, then `vitest run` (Node 22)
- **Shell script lint**: shellcheck on all auto-memory scripts (including `_lib.sh`), plus `auto-respawn/setup.sh` and `.github/scripts/`

`.github/workflows/install-smoke.yml` runs `.github/scripts/install-smoke.sh` on PRs, pushes to `main`, and nightly (Ubuntu and macOS, Node 22 and 24). It lays each skill out the way ClawHub ships it (flat `skills/<slug>/`, no executable bits), runs the documented setup, and checks that the skill ends up usable. The nightly run also installs the published versions with `npx clawhub install`. The workflow reports nothing itself: the follow-up workflow below opens the tracking issue.

`.github/workflows/install-smoke-follow-up.yml` runs `.github/scripts/install-smoke-follow-up.sh` each time an Install smoke test run finishes without success. GitHub sometimes never gives a macOS job a runner: the job ends as `cancelled` with `runner_id` 0, no steps, and the annotation "The job was not acquired by Runner of type hosted even after multiple attempts". When every job that did not succeed in the attempt ended that way, the script re-runs the failed jobs, until the run has had three attempts. An attempt with a job that did not succeed for any other reason is never re-run. For a nightly run that is not re-run, the script opens the issue "Nightly install smoke test is failing" or comments on it, and the issue says which it was: a real failure, or a runner that still had not arrived in the last attempt. Keep all three tests for a lost job. A job cancelled while still queued (a superseded PR run) differs from it only in the annotation, and a job that hits `timeout-minutes` also ends as `cancelled`, but with a runner and steps. The workflow is triggered by `workflow_run`, so GitHub always runs the copy on `main`, with a write token, for runs that can come from a fork. It may only call the GitHub API, and must never check out or run code from the run it follows up on. A change to it takes effect only once merged. To see what it decides for a past run without acting, run the script with `--dry-run <run id> <attempt>`.

`.github/workflows/resurrection-loop.yml` runs `.github/scripts/resurrection-loop.sh` nightly against live services: in a throwaway HOME it saves two memories to Auto Drive, anchors the head CID on the Chronos MemoryChain contract, wipes HOME, recovers both memories through `gethead` and a keyless `automemory-recall-chain.sh --restore-state`, then saves a third memory with the key read from `~/.openclaw/.env` and checks that it links to the recovered head. It reads the `AUTO_DRIVE_API_KEY_CI` and `CHRONOS_CI_WALLET_MNEMONIC` secrets and skips with a notice when either is missing. Keep it Chronos-only: it must never write to mainnet. Neither secret may reach logs or the environment of npm or tsx, and the recovery phrase must never reach argv. The API key does appear on curl's argv inside auto-memory's own scripts, which pass it as a header. README.md covers creating the secrets and topping up the wallet.

`.github/workflows/security-scan.yml` runs `.github/scripts/hermes-skill-scan.sh` on PRs, pushes to `main`, and nightly. It runs Hermes Agent's pre-install scanner (`tools/skills_guard.py`, inside the `HERMES_IMAGE` Docker image pinned by digest) on both skills in the ClawHub layout, and fails when Hermes would block the install or reports anything above LOW. LOW findings are informational and allowed, such as the one on the `allowed-tools:` line, which ClawHub's audit asks for. The nightly run also scans with the latest Hermes release (move the pin forward once that passes) and runs `.github/scripts/clawhub-audit.sh` on all four published listings, and opens a tracking issue when anything fails. `clawhub-audit.sh` fails when the version's `security.status` is `malicious`, when the audit never finishes, or when the skill-level moderation (a separate malware check) flags the skill. A `suspicious` status or `hasWarnings` true passes with a warning annotation on the run and ClawHub's findings in the log. Keep it that way: ClawScan gives both for what the skills do by design (permanent public uploads, a wallet), a single `note` sets `hasWarnings`, and it files the same finding under a different dimension from one audit to the next, so a stricter rule fails at random. ClawHub audits only published versions (`clawhub scan <path>` no longer works), so `publish.yml` also runs `clawhub-audit.sh` on both listings after publishing.

These scripts get the ClawHub layout from `lay_out_like_clawhub` in `.github/scripts/_clawhub-layout.sh`; reuse it for any new install test. CI lints that file directly, because shellcheck never reports warnings inside a sourced file.

## Code conventions

### TypeScript (auto-respawn)

- **Strict mode** enabled, ES2022 target, ESNext modules
- **ESLint** with `typescript-eslint/recommended` rules
- Unused imports/variables are errors. Prefix with `_` to suppress (e.g. `_unused`)
- Errors re-thrown from catch blocks must preserve the original: `throw new Error('message', { cause: err })`
- CLI outputs structured JSON on stdout, human-readable errors to stderr
- `package-lock.json` is committed and published to ClawHub, and `setup.sh` installs from it with `npm ci --omit=dev`. Without it every user resolves the dependency tree afresh, so an upstream release can break installs with no change here. Refresh it with npm 11 (`npx npm@11 install`) and commit the result: npm 10 can't resolve this tree from scratch, and run against the existing lockfile it strips the `libc` fields from platform-specific entries
- `tsx` is a runtime dependency (the documented commands run `node --import tsx auto-respawn.ts`), so it lives in `dependencies`, not `devDependencies`. Document that form rather than `npx tsx`: Node resolves `--import tsx` only from installed `node_modules` folders (the skill's own, or a parent directory's), while `npx` downloads the latest tsx when the local copy is missing, which ClawHub's audit flags
- `transfer`, `evm-transfer`, `fund-evm`, `withdraw`, and `remark` sign only with `--confirm`; without it they print a preview and exit 2 before decrypting any key. The signing functions in `lib/` take the `ConfirmedTransaction` that `confirmTransaction` (`lib/confirm.ts`) issues only for a `--confirm` run, and call `assertConfirmed` before signing, so they refuse anything that differs from the preview. Keep any new command that moves tokens or publishes data behind the same gate, in both places. `anchor` is deliberately ungated: once the user turns on automatic anchoring it runs after memory saves without a prompt, and `.github/scripts/resurrection-loop.sh` calls it unattended
- `package.json` overrides two transitive dependencies so `npm audit --omit=dev` stays clean: `ethers`' exact `ws` pin moves to a patched 8.x (GHSA-37g9-w4hg-h9qr), and `zod` moves to 4.x (GHSA-mrhx-c7xc-m3w5), which `@autonomys/auto-consensus` declares as `^3` but only uses for one two-field `z.object` in `transactionFees`. Drop each override once the upstream package depends on a fixed version
- Do not add a `permissions:` list to auto-respawn's SKILL.md frontmatter to clear SkillSpector's LP1 finding (undeclared `env`). 1.4.2 declared `[env]`, and ClawHub's ClawScan read it as the skill's whole access and flagged its network and wallet file access as understated. Listing those as well adds LP4 findings, because SkillSpector does not detect Node `fs` or network use

### Shell (auto-memory)

- All scripts use `set -euo pipefail`
- Shellcheck clean at warning level (`-S warning`)
- ClawHub installs strip executable bits, so docs invoke scripts as `bash scripts/<name>.sh`, and scripts call each other through `bash` too

## Architecture notes

### Wallets

Each wallet derives two addresses from a single BIP39 mnemonic:
- **Consensus** (`su...`) — SR25519 keypair, Autonomys SS58 prefix 6094
- **EVM** (`0x...`) — BIP44 path `m/44'/60'/0'/0/0`

Both keys are independently encrypted and stored in one wallet file at `~/.openclaw/auto-respawn/wallets/<name>.json`. Wallet names are sanitised with `basename()` to prevent path traversal.

### Networks

- **chronos** (testnet) — tAI3 tokens, faucet at autonomysfaucet.xyz
- **mainnet** — AI3 tokens with real value

Default is chronos. Set via `--network` flag or `AUTO_RESPAWN_NETWORK` env var. Invalid values throw an error (no silent defaults).

### MemoryChain contract

Stores CID strings directly (not hashes). Two functions:
- `updateHead(string cid)` — write, costs gas
- `getHead(address) → string` — read, free

Deployed at:
- Mainnet: `0x51DAedAFfFf631820a4650a773096A69cB199A3c`
- Chronos: `0x5fa47C8F3B519deF692BD9C87179d69a6f4EBf11`

Override with `AUTO_RESPAWN_CONTRACT_ADDRESS` env var.

### Connection management

WebSocket providers must be properly cleaned up. Always `await provider.destroy()` and use try/finally blocks to ensure `disconnectApi` and `disconnectEvmProvider` are called even on errors.

## Using the skills

Each skill's `SKILL.md` is the authoritative reference for agents. In brief:

- **auto-memory** works standalone — it stores files and builds memory chains using the Auto Drive API. Requires an `AUTO_DRIVE_API_KEY`.
- **auto-respawn** provides the on-chain identity layer — wallets, balances, transfers, and CID anchoring. It requires auto-memory (or similar) to have something worth anchoring.

The two skills are complementary but auto-memory is independently useful without auto-respawn.
