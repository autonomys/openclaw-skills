import { describe, it, expect, vi } from 'vitest'
import type { ethers } from 'ethers'
import { anchorCid, getHeadCid } from '../lib/memory-chain.js'

/**
 * MemoryChain contract tests, with the contract and provider mocked so no RPC
 * connection is needed.
 */

const TEST_EVM_ADDRESS = '0xd8dA6BF26964aF9D7eEd9e03E53415D37aA96045'
const TEST_CID = 'bafkr6ib4upo5c6grxybmvlj5lwv3c2i6233mftqz2yytce4ukt7noonhva'

function createReadContract(head: string) {
  return { getHead: vi.fn().mockResolvedValue(head) } as unknown as ethers.Contract
}

function createUnfundedContract() {
  const updateHead = Object.assign(vi.fn(), {
    estimateGas: vi.fn().mockResolvedValue(50_000n),
  })
  return {
    updateHead,
    runner: {
      provider: {
        getFeeData: vi.fn().mockResolvedValue({ gasPrice: 1_000_000_000n }),
        getBalance: vi.fn().mockResolvedValue(0n),
      },
    },
  } as unknown as ethers.Contract
}

describe('getHeadCid', () => {
  it('returns the anchored CID', async () => {
    const result = await getHeadCid(createReadContract(TEST_CID), TEST_EVM_ADDRESS, 'chronos')

    expect(result).toEqual({ evmAddress: TEST_EVM_ADDRESS, cid: TEST_CID, network: 'chronos' })
  })

  it('reports cid as null, not a missing field, when nothing is anchored', async () => {
    const result = await getHeadCid(createReadContract(''), TEST_EVM_ADDRESS, 'chronos')

    expect(result.cid).toBeNull()
    expect(JSON.parse(JSON.stringify(result))).toHaveProperty('cid', null)
  })
})

describe('anchorCid with too little EVM balance', () => {
  it('names the wallet and points a chronos wallet at the faucet', async () => {
    const contract = createUnfundedContract()

    await expect(anchorCid(contract, TEST_CID, TEST_EVM_ADDRESS, 'chronos', 'my-agent')).rejects.toThrow(
      /Need ~0\.00005 tAI3, have 0\.0\. Send tAI3 to 0xd8dA6BF26964aF9D7eEd9e03E53415D37aA96045 on Auto-EVM: the faucet at https:\/\/autonomysfaucet\.xyz\/.*fund-evm --from my-agent --amount 1 --network chronos/,
    )
    expect(contract.updateHead).not.toHaveBeenCalled()
  })

  it('suggests the bridge on mainnet', async () => {
    const contract = createUnfundedContract()

    await expect(anchorCid(contract, TEST_CID, TEST_EVM_ADDRESS, 'mainnet', 'my-agent')).rejects.toThrow(
      /Need ~0\.00005 AI3, have 0\.0\. Bridge AI3 from the wallet's consensus address with: fund-evm --from my-agent --amount 1 --network mainnet/,
    )
  })
})
