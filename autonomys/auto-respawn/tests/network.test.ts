import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { resolveNetwork, tokenSymbol, isMainnet, evmFundingHint } from '../lib/network.js'

describe('resolveNetwork', () => {
  const originalEnv = process.env.AUTO_RESPAWN_NETWORK

  beforeEach(() => {
    delete process.env.AUTO_RESPAWN_NETWORK
  })

  // Restore after all tests
  afterEach(() => {
    if (originalEnv !== undefined) {
      process.env.AUTO_RESPAWN_NETWORK = originalEnv
    } else {
      delete process.env.AUTO_RESPAWN_NETWORK
    }
  })

  it('returns chronos when no flag or env is set', () => {
    expect(resolveNetwork()).toBe('chronos')
  })

  it('returns the flag value when provided', () => {
    expect(resolveNetwork('mainnet')).toBe('mainnet')
    expect(resolveNetwork('chronos')).toBe('chronos')
  })

  it('flag takes precedence over env var', () => {
    process.env.AUTO_RESPAWN_NETWORK = 'mainnet'
    expect(resolveNetwork('chronos')).toBe('chronos')
  })

  it('falls back to env var when no flag', () => {
    process.env.AUTO_RESPAWN_NETWORK = 'mainnet'
    expect(resolveNetwork()).toBe('mainnet')
  })

  it('throws on invalid flag value', () => {
    expect(() => resolveNetwork('testnet')).toThrow(/Unknown network/)
  })

  it('throws on invalid env var value', () => {
    process.env.AUTO_RESPAWN_NETWORK = 'invalid'
    expect(() => resolveNetwork()).toThrow(/Unknown AUTO_RESPAWN_NETWORK/)
  })
})

describe('tokenSymbol', () => {
  it('returns tAI3 for chronos', () => {
    expect(tokenSymbol('chronos')).toBe('tAI3')
  })

  it('returns AI3 for mainnet', () => {
    expect(tokenSymbol('mainnet')).toBe('AI3')
  })
})

describe('isMainnet', () => {
  it('returns true for mainnet', () => {
    expect(isMainnet('mainnet')).toBe(true)
  })

  it('returns false for chronos', () => {
    expect(isMainnet('chronos')).toBe(false)
  })
})

describe('evmFundingHint', () => {
  const address = '0x0000000000000000000000000000000000000001'

  it('names a wallet whose name is safe to run as written', () => {
    expect(evmFundingHint('chronos', address, 'my-agent.v2')).toContain('fund-evm --from my-agent.v2 --amount 1')
  })

  it('uses the placeholder for a name that would need shell quoting', () => {
    for (const name of ['my agent', '$(touch x)', "it's"]) {
      const hint = evmFundingHint('mainnet', address, name)
      expect(hint).toContain('fund-evm --from <wallet> --amount 1')
      expect(hint).not.toContain(name)
    }
  })
})
