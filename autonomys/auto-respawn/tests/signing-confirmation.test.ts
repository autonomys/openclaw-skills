import { describe, it, expect, vi, beforeEach } from 'vitest'
import type { ApiPromise } from '@polkadot/api'
import type { KeyringPair } from '@polkadot/keyring/types'
import type { ethers } from 'ethers'
import type { ConfirmedTransaction, PendingTransaction } from '../lib/confirm.js'

/**
 * Every function that signs a transfer, bridge, or remark must refuse to sign
 * unless it is handed the confirmation that --confirm produces, for exactly
 * the transaction it is about to send. The chain calls are mocked, so a test
 * that let a transaction through would only record the call.
 */

vi.mock('@autonomys/auto-utils', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@autonomys/auto-utils')>()),
  signAndSendTx: vi.fn(async () => ({ success: false, txHash: '0xtx', blockHash: '0xblock', events: [] })),
}))
vi.mock('@autonomys/auto-consensus', () => ({
  transfer: vi.fn(() => 'transfer-extrinsic'),
  remark: vi.fn(() => 'remark-extrinsic'),
}))
vi.mock('@autonomys/auto-xdm', () => ({
  transporterTransfer: vi.fn(() => 'xdm-extrinsic'),
  transferToConsensus: vi.fn(async () => ({
    success: true,
    transactionHash: '0xtx',
    blockNumber: 1,
    blockHash: '0xblock',
    gasUsed: 21000n,
  })),
}))

const { signAndSendTx } = await import('@autonomys/auto-utils')
const { transferToConsensus } = await import('@autonomys/auto-xdm')
const { confirmTransaction, assertConfirmed } = await import('../lib/confirm.js')
const { transferTokens } = await import('../lib/transfer.js')
const { submitRemark } = await import('../lib/remark.js')
const { fundEvm, withdrawToConsensus } = await import('../lib/xdm.js')
const { transferEvmTokens } = await import('../lib/evm-transfer.js')

const CONSENSUS = 'sufmoyKii8Se1QaUz8wQSN9YBypcNtpi2d6XKPkpCxr3kZC5m'
const CONSENSUS_GENERIC = '5GmS1wtCfR4tK5SSgnZbVT4kYw5W8NmxmijcsxCQE6oLW6A8'
const EVM_FROM = '0x1234567890123456789012345678901234567890'
const EVM_TO = '0xd8dA6BF26964aF9D7eEd9e03E53415D37aA96045'

const api = {} as ApiPromise
const pair = { address: CONSENSUS } as KeyringPair
const evmSigner = {
  address: EVM_FROM,
  getAddress: vi.fn(async () => EVM_FROM),
  provider: {
    getBalance: vi.fn(async () => 10_000_000_000_000_000_000n),
    getFeeData: vi.fn(async () => ({ gasPrice: 1_000_000_000n, maxFeePerGas: null })),
  },
  sendTransaction: vi.fn(async () => ({
    wait: async () => ({ status: 1, hash: '0xtx', blockNumber: 1, blockHash: '0xblock', gasUsed: 21000n }),
  })),
} as unknown as ethers.Wallet

function confirm(pending: PendingTransaction): ConfirmedTransaction {
  const confirmed = confirmTransaction({ confirm: 'true' }, pending)
  if (!confirmed) throw new Error('expected --confirm to confirm the transaction')
  return confirmed
}

interface SigningCase {
  name: string
  pending: PendingTransaction
  send: (confirmed: ConfirmedTransaction | undefined) => Promise<unknown>
  signer: () => unknown
}

const cases: SigningCase[] = [
  {
    name: 'transferTokens',
    pending: { command: 'transfer', network: 'chronos', wallet: 'w', from: CONSENSUS, to: CONSENSUS, amount: '1' },
    send: (c) => transferTokens(api, pair, CONSENSUS_GENERIC, '1', 'chronos', c as ConfirmedTransaction),
    signer: () => signAndSendTx,
  },
  {
    name: 'submitRemark',
    pending: { command: 'remark', network: 'chronos', wallet: 'w', from: CONSENSUS, data: 'hello' },
    send: (c) => submitRemark(api, pair, 'hello', 'chronos', c as ConfirmedTransaction),
    signer: () => signAndSendTx,
  },
  {
    name: 'fundEvm',
    pending: { command: 'fund-evm', network: 'chronos', wallet: 'w', from: CONSENSUS, to: EVM_FROM, amount: '1' },
    send: (c) => fundEvm(api, pair, EVM_FROM, '1', 'chronos', c as ConfirmedTransaction),
    signer: () => signAndSendTx,
  },
  {
    name: 'withdrawToConsensus',
    pending: { command: 'withdraw', network: 'chronos', wallet: 'w', from: EVM_FROM, to: CONSENSUS, amount: '1' },
    send: (c) => withdrawToConsensus(evmSigner, CONSENSUS, '1', 'chronos', c as ConfirmedTransaction),
    signer: () => transferToConsensus,
  },
  {
    name: 'transferEvmTokens',
    pending: { command: 'evm-transfer', network: 'chronos', wallet: 'w', from: EVM_FROM, to: EVM_TO, amount: '1' },
    send: (c) => transferEvmTokens(evmSigner, EVM_TO, '1', 'chronos', c as ConfirmedTransaction),
    signer: () => evmSigner.sendTransaction,
  },
]

beforeEach(() => {
  vi.clearAllMocks()
})

describe.each(cases)('$name', ({ pending, send, signer }) => {
  it('signs nothing without a confirmation', async () => {
    await expect(send(undefined)).rejects.toThrow(/Refusing to sign/)
    expect(signer()).not.toHaveBeenCalled()
  })

  it('signs nothing with a confirmation for another network', async () => {
    await expect(send(confirm({ ...pending, network: 'mainnet' }))).rejects.toThrow(/Refusing to sign/)
    expect(signer()).not.toHaveBeenCalled()
  })

  it('signs nothing with a copy of a confirmation', async () => {
    await expect(send({ ...confirm(pending) })).rejects.toThrow(/Refusing to sign/)
    expect(signer()).not.toHaveBeenCalled()
  })

  it('signs the transaction that was confirmed', async () => {
    await send(confirm(pending))
    expect(signer()).toHaveBeenCalledTimes(1)
  })
})

describe('confirmTransaction', () => {
  const pending: PendingTransaction = {
    command: 'transfer',
    network: 'chronos',
    wallet: 'w',
    from: CONSENSUS,
    to: CONSENSUS,
    amount: '1',
  }

  it('confirms nothing without --confirm', () => {
    expect(confirmTransaction({ from: 'w' }, pending)).toBeUndefined()
  })

  it('rejects a value passed to --confirm', () => {
    expect(() => confirmTransaction({ confirm: 'yes' }, pending)).toThrow(/--confirm takes no value/)
  })

  it('issues a confirmation that cannot be changed afterwards', () => {
    const confirmed = confirm(pending) as unknown as Record<string, unknown>
    expect(() => {
      confirmed.amount = '1000'
    }).toThrow(TypeError)
  })
})

describe('assertConfirmed', () => {
  const pending: PendingTransaction = {
    command: 'transfer',
    network: 'chronos',
    wallet: 'w',
    from: CONSENSUS,
    to: CONSENSUS,
    amount: '1',
  }
  const { wallet: _wallet, ...transaction } = pending

  it('accepts the exact transaction that was confirmed', () => {
    expect(() => assertConfirmed(confirm(pending), transaction)).not.toThrow()
  })

  it.each([
    ['command', { ...transaction, command: 'evm-transfer' as const }],
    ['sender', { ...transaction, from: EVM_FROM }],
    ['recipient', { ...transaction, to: EVM_TO }],
    ['amount', { ...transaction, amount: '1000' }],
  ])('refuses a transaction with a different %s', (_field, changed) => {
    expect(() => assertConfirmed(confirm(pending), changed)).toThrow(/Refusing to sign/)
  })

  it('refuses a remark with different data', () => {
    const remark: PendingTransaction = { command: 'remark', network: 'chronos', wallet: 'w', from: CONSENSUS, data: 'a' }
    expect(() =>
      assertConfirmed(confirm(remark), { command: 'remark', network: 'chronos', from: CONSENSUS, data: 'b' }),
    ).toThrow(/Refusing to sign/)
  })
})
