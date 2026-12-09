import { describe, it, expect, beforeAll, afterAll } from 'vitest'
import { execFile } from 'node:child_process'
import { existsSync } from 'node:fs'
import { mkdtemp, rm } from 'node:fs/promises'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { fileURLToPath } from 'node:url'

/**
 * Runs the real CLI against a throwaway wallet in a temp HOME. The previews
 * run with no passphrase available, so a command that tried to decrypt a key
 * or sign would fail instead of printing a preview.
 */

const SKILL_DIR = fileURLToPath(new URL('..', import.meta.url))
const TIMEOUT_MS = 60_000

interface CliResult {
  code: number
  stdout: string
  stderr: string
}

let home: string
let address: string
let evmAddress: string

function cli(args: string[], extraEnv: Record<string, string> = {}): Promise<CliResult> {
  return new Promise((resolve) => {
    execFile(
      process.execPath,
      ['--import', 'tsx', 'auto-respawn.ts', ...args],
      { cwd: SKILL_DIR, env: { PATH: process.env.PATH ?? '', HOME: home, ...extraEnv } },
      (err, stdout, stderr) => {
        const code = err ? (typeof err.code === 'number' ? err.code : -1) : 0
        resolve({ code, stdout, stderr })
      },
    )
  })
}

beforeAll(async () => {
  home = await mkdtemp(join(tmpdir(), 'auto-respawn-confirm-'))
  const created = await cli(['wallet', 'create', '--name', 'gate'], { AUTO_RESPAWN_PASSPHRASE: 'confirm-gate-test' })
  expect(created.code).toBe(0)
  const wallet = JSON.parse(created.stdout) as { address: string; evmAddress: string }
  address = wallet.address
  evmAddress = wallet.evmAddress
}, TIMEOUT_MS)

afterAll(async () => {
  await rm(home, { recursive: true, force: true })
})

describe('signing commands without --confirm', () => {
  const cases = [
    { command: 'transfer', args: () => ['--to', address, '--amount', '1.5'], from: () => address, to: () => address },
    { command: 'evm-transfer', args: () => ['--to', evmAddress, '--amount', '0.5'], from: () => evmAddress, to: () => evmAddress },
    { command: 'fund-evm', args: () => ['--amount', '1'], from: () => address, to: () => evmAddress },
    { command: 'withdraw', args: () => ['--amount', '1'], from: () => evmAddress, to: () => address },
  ]

  for (const c of cases) {
    it(`${c.command} prints a preview, sends nothing, and exits 2`, async () => {
      const result = await cli([c.command, '--from', 'gate', ...c.args()])
      expect(result.code).toBe(2)
      expect(result.stderr).toMatch(/Not sent/)
      const preview = JSON.parse(result.stdout)
      expect(preview).toMatchObject({
        confirmed: false,
        command: c.command,
        network: 'chronos',
        wallet: 'gate',
        from: c.from(),
        to: c.to(),
        symbol: 'tAI3',
      })
      expect(preview.warning).toBeUndefined()
    }, TIMEOUT_MS)
  }

  it('warns about real tokens on mainnet', async () => {
    const result = await cli(['transfer', '--from', 'gate', '--to', address, '--amount', '1', '--network', 'mainnet'])
    expect(result.code).toBe(2)
    const preview = JSON.parse(result.stdout)
    expect(preview).toMatchObject({ network: 'mainnet', symbol: 'AI3' })
    expect(preview.warning).toMatch(/real AI3/)
  }, TIMEOUT_MS)

  it('remark prints the exact data, writes nothing, and exits 2', async () => {
    const result = await cli(['remark', '--from', 'gate', '--data', 'hello chain'])
    expect(result.code).toBe(2)
    expect(result.stderr).toMatch(/Not sent/)
    const preview = JSON.parse(result.stdout)
    expect(preview).toMatchObject({
      confirmed: false,
      command: 'remark',
      network: 'chronos',
      wallet: 'gate',
      from: address,
      data: 'hello chain',
    })
    expect(preview.notice).toMatch(/permanent, public/)
    expect(preview.warning).toBeUndefined()
  }, TIMEOUT_MS)

  it('warns about the real AI3 fee for a mainnet remark', async () => {
    const result = await cli(['remark', '--from', 'gate', '--data', 'hello chain', '--network', 'mainnet'])
    expect(result.code).toBe(2)
    const preview = JSON.parse(result.stdout)
    expect(preview).toMatchObject({ command: 'remark', network: 'mainnet', symbol: 'AI3' })
    expect(preview.warning).toMatch(/fee is paid in real AI3/)
  }, TIMEOUT_MS)

  it('rejects a value passed to --confirm', async () => {
    const result = await cli(['fund-evm', '--from', 'gate', '--amount', '1', '--confirm', 'yes'])
    expect(result.code).toBe(1)
    expect(result.stderr).toMatch(/--confirm takes no value/)
    expect(result.stdout).toBe('')
  }, TIMEOUT_MS)

  it('rejects an invalid recipient before showing a preview', async () => {
    const result = await cli(['transfer', '--from', 'gate', '--to', '0x1234', '--amount', '1'])
    expect(result.code).toBe(1)
    expect(result.stdout).toBe('')
  }, TIMEOUT_MS)
})

describe('flags given no value', () => {
  it('remark refuses a missing --data instead of previewing "true"', async () => {
    const result = await cli(['remark', '--from', 'gate', '--data'])
    expect(result.code).toBe(1)
    expect(result.stderr).toMatch(/--data needs a value/)
    expect(result.stdout).toBe('')
  }, TIMEOUT_MS)

  it('remark refuses --data followed by --confirm instead of publishing "true"', async () => {
    const result = await cli(['remark', '--from', 'gate', '--data', '--confirm'])
    expect(result.code).toBe(1)
    expect(result.stderr).toMatch(/--data needs a value/)
    expect(result.stdout).toBe('')
  }, TIMEOUT_MS)

  it('wallet create refuses a missing --passphrase instead of encrypting with "true"', async () => {
    const result = await cli(['wallet', 'create', '--name', 'bare', '--passphrase'])
    expect(result.code).toBe(1)
    expect(result.stderr).toMatch(/--passphrase needs a value/)
    expect(existsSync(join(home, '.openclaw', 'auto-respawn', 'wallets', 'bare.json'))).toBe(false)
  }, TIMEOUT_MS)
})
