import { describe, expect, test } from "bun:test"
import { createHash } from "node:crypto"
import { readFileSync } from "node:fs"
import {
  AgentFleetJoinCache,
  decodeAgentRegistryReply,
  joinAgentFleetResidence,
} from "../../packages/core/src/features/alfonso-core/client.ts"

const here = new URL("./", import.meta.url)
const text = (name) => readFileSync(new URL(name, here), "utf8")
const identity = JSON.parse(text("entorhinal-served.json"))
const core = JSON.parse(text("core-served.json"))
const vector = JSON.parse(text("join.json"))
const coreAvatarRead = JSON.parse(text("../../crates/prefrontal-core-module/tests/fixtures/agent_avatar_read/contract_vectors.json"))

function reads(c) {
  const error = new Error(`${c.failedRead.code}: ${c.failedRead.message}`)
  return {
    error,
    left: c.side === "identity" ? Promise.reject(error) : Promise.resolve(c.identityReply.agents),
    right: c.side === "core" ? Promise.reject(error) : Promise.resolve(c.coreReply.agents),
  }
}

describe("fleet-two-call-v3", () => {
  test("digests cover every published fixture and generator", () => {
    const lines = text("SHA256SUMS").trim().split("\n")
    const names = lines.map((line) => line.slice(66))
    expect(names).toEqual([
      "README.md", "contract.test.js", "core-served.json", "entorhinal-export.rs.txt",
      "entorhinal-served.json", "generate-join.mjs", "join.json", "prepare-entorhinal.py",
    ])
    for (const line of lines) {
      const [expected, name] = line.split("  ")
      expect(createHash("sha256").update(readFileSync(new URL(name, here))).digest("hex")).toBe(expected)
    }
  })

  test("served full and unchanged replies keep separate token domains", () => {
    expect(identity.agents_imported).toBe(4)
    expect(identity.op).toBe("agent.fleet_identity")
    expect(core.op).toBe("fleet.status")
    for (const source of [identity, core]) {
      expect(source.full.result.unchanged).toBe(false)
      expect(source.full.result.agents.length).toBe(4)
      expect(source.unchanged.result.unchanged).toBe(true)
      expect(source.unchanged.result).not.toHaveProperty("agents")
      expect(source.unchanged.request.token).toBe(source.full.result.token)
      expect(source.unchanged.result.token).toBe(source.full.result.token)
      expect(source.invalid_request.error.code).toBe("invalid_request")
    }
    expect(identity.full.result.token).toBe(`${identity.full.result.incarnation}:${identity.full.result.generation}`)
    expect(identity.agent_list.result).not.toHaveProperty("token")
    expect(identity.agent_list.result.agents[0]).toHaveProperty("agent_id")
    expect(core.full.result).not.toHaveProperty("generation")
  })

  test("board and work summaries are additive and ignore future nested fields", () => {
    const reply = structuredClone(core.full.result)
    const row = reply.agents.find((row) => row.board.lanes.length > 0)
    expect(row.board.lanes[0]).toEqual({ laneId: "ln_11111111", title: "Ship Fleet", pending: 1, active: 1, blocked: 3, done: 1, onUser: 2 })
    expect(row.work).toEqual({ masons: 1, sidekicks: 2, consults: 1, campaigns: 0 })
    row.board.future = true
    row.board.lanes[0].future = true
    row.work.future = true
    const decoded = decodeAgentRegistryReply("fleet.status", reply)
    expect(decoded.agents).toEqual(core.full.result.agents)
    const legacy = { token: "legacy", unchanged: false, agents: [{ agentId: "agent_old", residence: null }] }
    expect(decodeAgentRegistryReply("fleet.status", legacy)).toEqual(legacy)
  })

  test("fleet identity carries avatar fingerprints and omits unset avatars", () => {
    const agents = identity.full.result.agents
    expect(agents[0].avatar).toEqual({
      fingerprint: "b4c04a5d931e65a48e022b8943678d55",
      type: "creature.classic",
      version: 2,
    })
    expect(agents[1].avatar).toEqual({
      fingerprint: "7e979f241829d1e4bbf22b7fbdb419d4",
      type: "creature.classic",
    })
    expect(agents[1].avatar).not.toHaveProperty("version")
    expect(agents[1].avatar).not.toHaveProperty("genome")
    expect(agents[2]).not.toHaveProperty("avatar")
    expect(agents[3]).not.toHaveProperty("avatar")
  })

  test("avatar_read preserves present-row order and records omissions and refusals", () => {
    const read = identity.avatar_read
    expect(read.op).toBe("agent.avatar_read")
    expect(read.all_present.request.agentIds).toEqual([
      "agent_0000000000000001",
      "agent_0000000000000002",
    ])
    expect(read.all_present.result.avatars.map((avatar) => avatar.agentId)).toEqual(read.all_present.request.agentIds)
    expect(read.all_present.result.avatars[0]).toMatchObject({ type: "creature.classic", version: 2 })
    expect(read.all_present.result.avatars[1]).toMatchObject({ type: "creature.classic" })
    expect(read.all_present.result.avatars[1]).not.toHaveProperty("version")

    expect(read.some_missing.request.agentIds).toEqual([
      "agent_0000000000000001",
      "agent_0000000000000003",
      "agent_0000000000000099",
      "agent_0000000000000002",
    ])
    expect(read.some_missing.result.avatars.map((avatar) => avatar.agentId)).toEqual([
      "agent_0000000000000001",
      "agent_0000000000000002",
    ])
    expect(read.some_missing.result.avatars).toHaveLength(2)
    expect(read.invalid_size.request.agentIds).toHaveLength(65)
    expect(read.invalid_size.error).toEqual({
      code: "invalid_request",
      message: "agentIds must contain 1..=64 non-empty entries",
    })

    expect(coreAvatarRead.version).toBe("avatar-read-vectors-v1.0")
    expect(Object.keys(coreAvatarRead.vectors[1].reply).sort()).toEqual(["avatars"])
    expect(Object.keys(read.all_present.result).sort()).toEqual(["avatars", "generation", "incarnation"])
    expect(read.all_present.result.generation).toBe(identity.full.result.generation)
    expect(read.all_present.result.incarnation).toBe(identity.full.result.incarnation)
    expect(Object.keys(read.all_present.result.avatars[0]).sort()).toEqual(
      Object.keys(coreAvatarRead.vectors[1].reply.avatars[0]).sort(),
    )
  })

  test("real client joins served replies and preserves all three states", () => {
    expect(vector.tag).toBe("fleet-two-call-v3")
    const c = vector.success
    expect(c.identityReply).toEqual(identity.full.result)
    expect(c.coreReply).toEqual(core.full.result)
    const rows = joinAgentFleetResidence(c.identityReply.agents, c.coreReply.agents)
    expect(rows).toEqual(c.expectedJoinedRows)
    expect(rows.map((r) => r.agentId)).toEqual(identity.full.result.agents.map((r) => r.agentId))
    expect(rows[0].residence).toBeNull()
    expect(rows[0]).not.toHaveProperty("pendingAskCount")
    expect(rows[1]).not.toHaveProperty("residence")
    expect(rows[1]).not.toHaveProperty("pendingAskCount")
    expect(rows[2].residence.state).toBe("active")
    expect(rows[2].board.statusState).toBe("focused")
    expect(rows[2].pendingAskCount).toBe(1)
    expect(rows[2].latestActivityMs).toBe(6000)
    expect(rows[3].residence.state).toBe("sleeping")
    // v2: each core row carries the resident session's activity. The identity-only
    // row has no core row, so it has no activity either.
    expect(rows.map((r) => r.activity)).toEqual(["unknown", undefined, "busy", "idle"])
    expect(rows.map((r) => r.activityAtMs)).toEqual([undefined, undefined, 12000, 11500])
    expect(rows[2].latestActivityMs).toBe(6000)
    expect(rows[3].latestActivityMs).toBe(7000)
    for (const row of c.coreReply.agents) expect(["busy", "idle", "unknown"]).toContain(row.activity)
    expect(rows.some((r) => r.agentId === "agent_0000000000000005")).toBe(false)
    expect(c.expectedStates.map((r) => r.state)).toEqual(["not_running", "unknown", "running", "running"])
  })

  for (const c of vector.duplicates) {
    test(`${c.name} refuses instead of overwriting`, () => {
      expect(() => joinAgentFleetResidence(c.identityReply.agents, c.coreReply.agents)).toThrow(c.expectedError.message)
    })
  }

  for (const c of vector.failures) {
    test(`${c.name} never publishes a partial join`, async () => {
      const cache = new AgentFleetJoinCache()
      if (c.previousCompleteRows) {
        const previous = await cache.refresh(Promise.resolve(identity.full.result.agents), Promise.resolve(core.full.result.agents))
        expect(previous).toEqual(c.previousCompleteRows)
      }
      const { error, left, right } = reads(c)
      if (c.expectedError) {
        expect(error.message).toBe(c.expectedError.message)
        await expect(cache.refresh(left, right)).rejects.toBe(error)
      } else {
        expect(await cache.refresh(left, right)).toEqual(c.expectedJoinedRows)
        expect(c.expectedJoinedRows).toEqual(vector.success.expectedJoinedRows)
      }
    })
  }

  test("duplicate refusal with a warm cache preserves the previous complete join", async () => {
    const cache = new AgentFleetJoinCache()
    const prior = await cache.refresh(Promise.resolve(identity.full.result.agents), Promise.resolve(core.full.result.agents))
    const duplicate = vector.duplicates[0]
    await expect(cache.refresh(Promise.resolve(duplicate.identityReply.agents), Promise.resolve(duplicate.coreReply.agents))).rejects.toThrow(duplicate.expectedError.message)
    expect(await cache.refresh(Promise.reject(new Error("offline")), Promise.resolve(core.full.result.agents))).toEqual(prior)
  })
})
