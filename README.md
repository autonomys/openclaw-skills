# openclaw-skills

Agent skills that give AI agents permanent memory and on-chain identity on the Autonomys Network. Compatible with both [OpenClaw](https://openclaw.ai) and [Hermes Agent](https://hermes-agent.nousresearch.com) — they share the [agentskills.io](https://agentskills.io/specification) `SKILL.md` standard.

## Structure

```
autonomys/
├── auto-memory/     # Permanent storage and memory chains (primary)
├── auto-drive/      # ⚠️ Deprecated — renamed to auto-memory
└── auto-respawn/    # On-chain identity and memory anchoring
```

Each skill lives in its own directory under `autonomys/` with a `SKILL.md` that defines the skill interface, installation steps, and usage instructions.

## Compatibility

Both skills install on **[OpenClaw](https://openclaw.ai)** and **[Hermes Agent](https://hermes-agent.nousresearch.com)** from a single `SKILL.md` each. They follow the [agentskills.io](https://agentskills.io/specification) standard: OpenClaw-specific config lives under `metadata.openclaw` and Hermes-specific config under `metadata.hermes`, so each runtime reads what it needs and ignores the rest. Both skills pass Hermes's pre-install security scanner with a `SAFE` verdict at the community trust tier.

## Skills

### auto-memory

[clawhub.ai/0xautonomys/permanent-memory](https://clawhub.ai/0xautonomys/permanent-memory)

```bash
# OpenClaw
npx clawhub install permanent-memory

# Hermes Agent
hermes skills install clawhub/0xautonomys/permanent-memory
```

Permanent decentralized storage via the Autonomys Auto Drive API. Gives your agent:

- **Permanent file storage** — upload any file to the Autonomys Network and get back a CID. The data is distributed across the network and never expires.
- **Memory chains** — save identity, knowledge, and key decisions as a linked list where each entry points to the previous one via CID. A future instance can reconstruct who it was from a single CID.
- **Local CID tracking** — the skill maintains a local state file (`automemory-state.json`) with the latest head CID, chain length, and timestamp. This means auto-memory is fully functional on its own — no wallet, no tokens, no on-chain transactions needed.

auto-memory only needs an Auto Drive API key (free at [ai3.storage](https://ai3.storage)). It's the right starting point for any agent that wants permanent memory.

### auto-respawn

[clawhub.ai/0xautonomys/respawn](https://clawhub.ai/0xautonomys/respawn)

```bash
# OpenClaw
npx clawhub install respawn

# Hermes Agent
hermes skills install clawhub/0xautonomys/respawn
```

On-chain identity and memory anchoring on the Autonomys Network. Gives your agent:

- **Permanent identity** — a wallet with two addresses (consensus `su...` and EVM `0x...`) derived from a single recovery phrase. This is the agent's verifiable on-chain identity.
- **Token management** — check balances, transfer tokens, and bridge between the consensus layer and Auto-EVM.
- **On-chain CID anchoring** — write the latest memory chain head CID to the MemoryChain smart contract. This makes the head CID recoverable from any machine using just the agent's EVM address — no local state needed.

auto-respawn **requires auto-memory** (or equivalent) to have something worth anchoring. It completes the resurrection loop: auto-memory builds the chain, auto-respawn anchors the pointer on-chain, and a new agent instance can recover everything from just its address. The reverse dependency does not apply — auto-memory works independently with local CID tracking.

### auto-drive (deprecated)

The original name for the auto-memory skill. Preserved for backward compatibility but no longer maintained. Use `autonomys/auto-memory/` instead.

## CI

GitHub Actions runs on PRs and pushes to `main` (`.github/workflows/ci.yml`):

- **TypeScript** — type check (`tsc --noEmit`), lint (`eslint .`), and test (`vitest run`) for auto-respawn (Node 22)
- **Shell**: `shellcheck -x -S warning` on all auto-memory scripts (including `_lib.sh`), `auto-respawn/setup.sh`, and `.github/scripts/`

`.github/workflows/install-smoke.yml` checks that both skills install cleanly and end up usable. It lays each skill out the way ClawHub ships it, follows the setup steps in its `SKILL.md`, and exercises it: auto-memory's scripts, and auto-respawn's setup, wallet commands and read-only chain queries on Chronos and mainnet. It runs on PRs, pushes to `main`, and nightly on Ubuntu and macOS with Node 22 and 24. The nightly run also installs the published versions from ClawHub. It needs no secrets.

GitHub sometimes never gives a macOS job a runner, and cancels the job after about 15 minutes without running it. `.github/workflows/install-smoke-follow-up.yml` runs after every smoke test run that did not succeed and handles that case:

- If every job that did not succeed never got a runner, it re-runs the failed jobs, up to three attempts in total.
- If any job did not succeed for another reason, nothing is re-run and the run stays red.
- When a nightly run is not re-run, it opens an issue titled "Nightly install smoke test is failing", or comments on it if it is already open. The issue says which it was: a real failure, or a runner that still had not arrived in the third attempt. A failed PR or push run opens no issue.

To see what it decides for a past run without re-running or reporting anything:

```bash
GITHUB_REPOSITORY=autonomys/openclaw-skills bash .github/scripts/install-smoke-follow-up.sh --dry-run <run id> <attempt>
```

### Security scans

`.github/workflows/security-scan.yml` checks both skills against the security scanners that Hermes Agent and ClawHub run. It needs no secrets.

- **Hermes install scan**, on PRs, pushes to `main`, and nightly: runs the scanner Hermes uses before installing a skill (`tools/skills_guard.py`) on both skills, laid out the way ClawHub ships them and treated as a community skill. It fails if Hermes would block the install or reports any finding above LOW. The scan uses a Hermes release pinned in `HERMES_IMAGE`. The nightly run also tries the latest release; when that passes, move the pin forward.
- **ClawHub audit**, nightly: ClawHub audits every published version with its own scanners and an AI review. `.github/scripts/clawhub-audit.sh` reads that audit for all four listings and fails if one is rated malicious or flagged by ClawHub's moderation. A suspicious rating or scanner warnings do not fail it: they show as a warning on the run, with ClawHub's findings in the job log. ClawHub gives them for what the skills do by design, such as uploading to permanent public storage and holding a wallet. A pull request can't be checked this way, because ClawHub only audits published versions.

A failed nightly run opens a tracking issue.

### Nightly resurrection loop

`.github/workflows/resurrection-loop.yml` runs `.github/scripts/resurrection-loop.sh` every night, and on demand from the Actions tab. It exercises the full resurrection loop against live services, in a throwaway HOME:

1. Installs both skills laid out the way ClawHub ships them (flat `skills/<slug>/`, no executable bits) and runs auto-respawn's `bash setup.sh`.
2. Imports the CI wallet from its recovery phrase and checks the wallet's Auto-EVM balance on Chronos.
3. Saves two memories with auto-memory, then recalls the chain from local state.
4. Anchors the head CID on the Chronos MemoryChain contract.
5. Wipes the HOME, reinstalls, re-imports the wallet, reads the head CID back with `gethead`, and walks the chain from it with no Auto Drive API key, restoring local state. That proves an agent can recover its memories from its wallet alone.
6. Saves the API key the way `setup-auto-memory.sh` does, saves a `soul.md` memory without the key in the environment, and checks that it links to the recovered head. That proves a resurrected agent continues its old chain rather than starting a new one.

The only chain write is the Chronos anchor; the job never sends anything to mainnet. Each run stores three memories of under 1KB each in Auto Drive and spends about 0.00003 tAI3 of gas at current Chronos prices. When a scheduled run fails, the job opens an issue titled "Nightly resurrection test is failing", or comments on it if it is already open.

#### Secrets

| Secret | What it holds |
|---|---|
| `AUTO_DRIVE_API_KEY_CI` | API key of an Auto Drive account used only by CI. Sign in at [ai3.storage](https://ai3.storage), then Developers, Create API Key. The free tier (20MB a month) is far more than the job uses. |
| `CHRONOS_CI_WALLET_MNEMONIC` | Recovery phrase of a wallet used only by CI and only on Chronos. Never fund it on mainnet. |

Add them under Settings, Secrets and variables, Actions, or with `gh secret set <NAME>`, which prompts for the value. Until both exist the job skips with a notice instead of failing. Forks skip the same way.

To create the wallet, run this from `autonomys/auto-respawn` after `bash setup.sh`. It prints the recovery phrase on stderr; store that as `CHRONOS_CI_WALLET_MNEMONIC`:

```bash
node --import tsx auto-respawn.ts wallet create --name ci
```

#### Topping up the CI wallet

The job warns when the wallet's EVM balance drops below 0.05 tAI3 and fails below 0.0001 tAI3, before it saves any memories. The warning and failure messages name the wallet's EVM address, which is what pays for anchors. To top it up:

1. Request tAI3 at [autonomysfaucet.xyz](https://autonomysfaucet.xyz/). The faucet pays out on Auto-EVM (chain ID 8700) to the browser wallet you connect, such as MetaMask. It needs a GitHub or Discord login and allows one request every 24 hours.
2. Send the tAI3 from that browser wallet to the CI wallet's EVM address on Auto-EVM. No bridging is needed.
3. Check the result from `autonomys/auto-respawn` with `node --import tsx auto-respawn.ts evm-balance <EVM address> --network chronos`, then re-run the workflow from the Actions tab.

If the CI wallet holds tAI3 on its consensus address instead, import the wallet from `autonomys/auto-respawn` and bridge it. Without `--mnemonic-stdin`, `wallet import` prompts for the recovery phrase, so the phrase stays out of your shell history. Bridging takes about 10 minutes; the minimum is 1 tAI3, and the consensus side needs a little left over for the bridge fee. Without `--confirm`, `fund-evm` only prints what it would send:

```bash
node --import tsx auto-respawn.ts wallet import --name ci
```

```bash
node --import tsx auto-respawn.ts fund-evm --from ci --amount 1 --network chronos --confirm
```

## Publishing

Skills are published to [ClawHub](https://docs.openclaw.ai) via `.github/workflows/publish.yml`. The workflow triggers on tags matching `*/v*`.

### How to publish a release

1. **Tag the commit** using the pattern `<skill>/v<semver>`:

   ```bash
   git tag auto-memory/v0.2.0
   git tag auto-respawn/v0.1.0-beta.3
   ```

2. **Push the tag:**

   ```bash
   git push origin auto-memory/v0.2.0
   ```

3. The workflow automatically:
   - Parses the skill name and version from the tag (strips the `v` prefix — ClawHub expects bare semver like `0.2.0`, not `v0.2.0`)
   - Resolves the skill directory (`autonomys/auto-memory` or `autonomys/auto-respawn`)
   - Validates that `SKILL.md` exists in the directory
   - Publishes to both ClawHub accounts (primary `0xautonomys` and legacy `jim-counter`)
   - Waits for ClawHub's security audit of the new version on both listings (usually 10 to 20 minutes) and fails if either is rated malicious or flagged by ClawHub's moderation. A suspicious rating or scanner warnings show as a warning on the run, with the findings in the job log. The version stays published either way.

### Supported skills

| Tag prefix | Directory | Primary slug (0xautonomys) | Legacy slug (jim-counter) | Display name |
|---|---|---|---|---|
| `auto-memory/v*` | `autonomys/auto-memory` | `permanent-memory` | `auto-memory` | Auto Memory |
| `auto-respawn/v*` | `autonomys/auto-respawn` | `respawn` | `auto-respawn` | Auto Respawn |

### Requirements

- `CLAWHUB_TOKEN_0XAUTONOMYS` repository secret — for the primary `0xautonomys` account
- `CLAWHUB_TOKEN` repository secret — for the legacy `jim-counter` account
- The tagged commit must contain a valid `SKILL.md` in the skill's directory
