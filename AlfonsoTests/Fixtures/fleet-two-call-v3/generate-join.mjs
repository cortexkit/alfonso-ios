// Run with Bun from the repository root. This calls the shared client join and
// failure cache; it does not implement a second join algorithm.
import { readFileSync, writeFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import {
  AgentFleetJoinCache,
  joinAgentFleetResidence,
} from "../../packages/core/src/features/alfonso-core/client.ts"

const here = new URL("./", import.meta.url)
const load = (name) => JSON.parse(readFileSync(new URL(name, here), "utf8"))
const identity = load("entorhinal-served.json")
const core = load("core-served.json")
const identityReply = identity.full.result
const coreReply = core.full.result
const joined = joinAgentFleetResidence(identityReply.agents, coreReply.agents)

function duplicateCase(name, side, row) {
  const left = [...identityReply.agents]
  const right = [...coreReply.agents]
  ;(side === "identity" ? left : right).push(row)
  try {
    joinAgentFleetResidence(left, right)
    throw new Error("duplicate was accepted")
  } catch (error) {
    if (error.message === "duplicate was accepted") throw error
    return { name, identityReply: { ...identityReply, agents: left }, coreReply: { ...coreReply, agents: right }, expectedError: { name: error.name, message: error.message } }
  }
}

async function failureCase(side, previous) {
  const cache = new AgentFleetJoinCache()
  if (previous) await cache.refresh(Promise.resolve(identityReply.agents), Promise.resolve(coreReply.agents))
  const refusal = (side === "identity" ? identity : core).unavailable.error
  const readError = new Error(`${refusal.code}: ${refusal.message}`)
  const left = side === "identity" ? Promise.reject(readError) : Promise.resolve(identityReply.agents)
  const right = side === "core" ? Promise.reject(readError) : Promise.resolve(coreReply.agents)
  try {
    const rows = await cache.refresh(left, right)
    return { name: `${side}-failure-${previous ? "warm" : "cold"}`, side, previousCompleteRows: joined, failedRead: refusal, identityReply: side === "identity" ? null : identityReply, coreReply: side === "core" ? null : coreReply, expectedJoinedRows: rows }
  } catch (error) {
    return { name: `${side}-failure-cold`, side, failedRead: refusal, identityReply: side === "identity" ? null : identityReply, coreReply: side === "core" ? null : coreReply, expectedError: { name: error.name, message: error.message } }
  }
}

const vector = {
  tag: "fleet-two-call-v3",
  success: {
    identityReply, coreReply, expectedJoinedRows: joined,
    expectedStates: joined.map((row) => ({ agentId: row.agentId, state: !Object.hasOwn(row, "residence") ? "unknown" : row.residence === null ? "not_running" : "running" })),
  },
  duplicates: [
    duplicateCase("duplicate-identity", "identity", identityReply.agents[0]),
    duplicateCase("duplicate-residence", "core", coreReply.agents[0]),
    duplicateCase("duplicate-core-only", "core", coreReply.agents.find((r) => !identityReply.agents.some((i) => i.agentId === r.agentId))),
  ],
  failures: [],
}
for (const side of ["identity", "core"]) {
  for (const previous of [true, false]) vector.failures.push(await failureCase(side, previous))
}
writeFileSync(fileURLToPath(new URL("join.json", here)), JSON.stringify(vector, null, 2) + "\n")
console.log(`generated ${vector.success.expectedJoinedRows.length} joined rows, ${vector.duplicates.length} duplicate refusals, ${vector.failures.length} source-failure cases`)
