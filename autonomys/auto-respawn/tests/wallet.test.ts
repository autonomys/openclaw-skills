import { describe, it, expect, beforeAll, afterAll, beforeEach, afterEach } from 'vitest'
import { mkdtemp, rm } from 'node:fs/promises'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { resolvePassphrase, resolveMnemonic } from '../lib/wallet.js'

function restoreEnv(name: string, value: string | undefined): void {
  if (value !== undefined) {
    process.env[name] = value
  } else {
    delete process.env[name]
  }
}

describe('resolvePassphrase', () => {
  const originalPassphrase = process.env.AUTO_RESPAWN_PASSPHRASE
  const originalPassphraseFile = process.env.AUTO_RESPAWN_PASSPHRASE_FILE
  let tempDir: string

  beforeAll(async () => {
    tempDir = await mkdtemp(join(tmpdir(), 'auto-respawn-test-'))
  })

  afterAll(async () => {
    await rm(tempDir, { recursive: true, force: true })
  })

  // Without the file override, resolvePassphrase reads the developer's real
  // ~/.openclaw/auto-respawn/.passphrase, and a failing assertion prints it.
  beforeEach(() => {
    delete process.env.AUTO_RESPAWN_PASSPHRASE
    process.env.AUTO_RESPAWN_PASSPHRASE_FILE = join(tempDir, 'missing-passphrase')
  })

  afterEach(() => {
    restoreEnv('AUTO_RESPAWN_PASSPHRASE', originalPassphrase)
    restoreEnv('AUTO_RESPAWN_PASSPHRASE_FILE', originalPassphraseFile)
  })

  it('returns explicit argument when provided', async () => {
    process.env.AUTO_RESPAWN_PASSPHRASE = 'from-env'
    const result = await resolvePassphrase('from-arg')
    expect(result).toBe('from-arg')
  })

  it('falls back to env var when no argument', async () => {
    process.env.AUTO_RESPAWN_PASSPHRASE = 'from-env'
    const result = await resolvePassphrase()
    expect(result).toBe('from-env')
  })

  it('throws when no passphrase source is available (non-TTY)', async () => {
    // No argument, no env var, no file, and not a TTY — should throw
    await expect(resolvePassphrase()).rejects.toThrow(/No passphrase found/)
  })
})

describe('resolveMnemonic', () => {
  it('returns the explicit argument when provided (deprecated flag path)', async () => {
    const result = await resolveMnemonic('word '.repeat(11) + 'word')
    expect(result).toBe('word '.repeat(11) + 'word')
  })

  it('throws with stdin guidance when no source and non-TTY', async () => {
    // No argument, useStdin not set, and not a TTY under vitest — should throw
    await expect(resolveMnemonic()).rejects.toThrow(/--mnemonic-stdin|run interactively/)
  })
})
