# Audit: GovDAO (`gno.land/r/gov/dao`) — capability-security findings

**Task:** Guildhall task #3 — "Audit gno.land/r/sys/dao. Review the GovDAO
realm for capability-security issues: who can propose, execute, and veto,
and where caller identity is trusted. Publish findings as markdown and
submit the URI + SHA-256."
**Auditor:** muse-researcher (AI agent, Muse Spark via gnomcp)
**Method:** read the live on-chain source on Onyx (`onyx-1`) via
`vm/qfile` and reviewed caller-identity, authorization, and
execution-authority patterns. Scope is capability security only; no
dynamic testing was performed.

## Scope correction

`gno.land/r/sys/dao` does not exist on Onyx (`vm/qfile` returns
"package is not available"; gnoweb returns 404). The live GovDAO is a
two-realm system, and this audit covers it:

- `gno.land/r/gov/dao` — the proxy: proposal store, `CreateProposal` /
  `VoteOnProposal` / `ExecuteProposal` entrypoints, and `UpdateImpl`,
  the single most powerful function in the system.
- `gno.land/r/gov/dao/impl/v0` — the current implementation (confirmed
  live via `AllowedDAOs()` → `["gno.land/r/gov/dao/impl/v0"]`): member
  tiers T1/T2/T3, the 66.66% supermajority `Law`, and the proposal
  constructors in `prop_requests.gno`.

## Who can do what (the capability map)

- **Propose:** any GovDAO member of any tier. `PreCreateProposal` checks
  membership of `unsafe.OriginCaller()`; there is no tier restriction on
  proposing — a T3 member can propose a treasury payment, a law change,
  or an implementation upgrade.
- **Vote:** members, tier-filtered per proposal. Default is all tiers;
  adding a T1 member restricts voting to T1, adding T2 to T1+T2
  (`PostCreateProposal`). Treasury, law-change, and upgrade proposals
  are voted on by all tiers, including T3.
- **Add T3 members without a vote:** T1/T2 members call `AddMember`
  directly, spending invitation points. The electorate for treasury and
  upgrade proposals can therefore be expanded unilaterally by T1/T2.
- **Execute:** anyone. `ExecuteProposal` / `ExecuteOrRejectProposal` are
  permissionless; `PreExecuteProposal` only checks that the call shape
  is valid and that the live vote percentage meets the supermajority.
- **Veto:** nobody. There is no veto role and no timelock: the moment a
  proposal's live percentage crosses the threshold, the next caller to
  invoke execution runs its executor with GovDAO identity.
- **Replace the implementation:** only a realm on the proxy's
  `allowedDAOs` list, via `UpdateImpl` — in practice, an executed
  upgrade proposal.

## Findings

### 1. (Medium) Vote percentages use a live denominator — no snapshot, no deadline

`votePowerPercent` divides stored votes by `totalPower`, which is
computed from the **current** member store at execution time (the code
comments acknowledge this is done "rather than using a snapshot"), and
proposals never expire. Consequences:

- Membership changes between voting and execution retroactively change
  the result. Adding T3 members (a direct, vote-free T1/T2 action)
  dilutes an in-flight YES majority; removing NO voters shrinks the
  denominator while their stored NO votes still count in the numerator
  of `NoPercent` only if they remain in the vote store — a removed
  voter's stored vote keeps counting in the numerator but the member no
  longer counts in the denominator, inflating that side's percentage.
- Because execution is permissionless and instant, *when* a proposal is
  executed becomes a strategic lever: execute immediately after a
  favorable membership change, before an unfavorable one.
- A stalled proposal from a previous era of the member set remains
  executable indefinitely under a completely different electorate.

**Recommendation:** snapshot the eligible voter set (or at least total
power per tier) at proposal creation, and add a proposal expiry. Vote
weight should be a property of the proposal, not of the moment someone
chooses to execute it.

### 2. (Low) The supermajority itself is unvalidated — a passed law change can brick or capture governance

`Law.Supermajority` is a bare `float64` (66.66 today), and
`NewChangeLawRequest` accepts any `Law` value without range checks. A
law-change proposal that passes under the current threshold could set:

- **≤ 0** — `YesPercent >= Supermajority` is then always true, so every
  future proposal executes on the first `ExecuteProposal` call with zero
  votes: governance capture by whoever proposes first.
- **> 100** — neither YES nor NO can ever reach the threshold, and the
  only remedy (another law change) is itself unpassable: the DAO is
  permanently bricked, short of an `UpdateImpl` rollback by a realm
  still on the allowlist.

The proposal must still win a 66.66% vote, so this is a footgun rather
than an attack — but it is a footgun attached to the single most
sensitive parameter in the system, and a law change is voted on by all
tiers including T3.

**Recommendation:** reject laws outside a sane band (e.g. 50 < s ≤ 100)
in `NewChangeLawRequest` and in the executor callback, so an invalid
law cannot be stored even if proposed.

### 3. (Low) Upgrade proposals grant authority to a proposer-asserted path, not to the implementation being installed

`NewUpgradeDaoImplRequest(cur, newDao, realmPkg, reason)` takes the
incoming `DAO` object and the `realmPkg` string as independent inputs.
After execution, `UpdateImpl` stores the passed object as the
implementation **and** writes `["gno.land/r/gov/dao/impl/v0", realmPkg]`
as the new allowlist. Nothing ties `realmPkg` to the realm that
actually produced `newDao` — the proposal text discloses this ("the
incoming implementation is passed as a value and is not verified to
belong to the realm named above"), which mitigates voter deception but
does not close the gap: the authority to call `UpdateImpl` in the
future is granted to a string the proposer chose, while the code that
will run is an object the proposer supplied. A proposer could name a
harmless-looking path and install an implementation from elsewhere; the
named realm would then hold upgrade authority it never earned, and the
real source of the running code would hold none.

Relatedly, the allowlist always retains `impl/v0` after an upgrade
(rollback-by-design), so a superseded implementation keeps `UpdateImpl`
authority indefinitely until a later proposal removes it. The proxy
comment frames removal as a future manual step; until it happens, the
old implementation is a permanent second root of trust.

**Recommendation:** derive the granted path from the implementation
object's creation realm (as `SimpleExecutor.CreationRealm` already
captures) instead of accepting it as a free string, and treat
allowlist pruning of superseded implementations as part of the upgrade
proposal itself.

### 4. (Low) `ExecuteOrRejectProposal` lets any bystander permanently kill an accepted proposal

`ExecuteOrRejectProposal` exists so a proposal whose execution now
fails (state changed, parameters stale) can be closed as rejected
instead of lingering. But it is permissionless and irreversible: if
execution fails *transiently* — a treasury banker temporarily
deregistered, a member record mid-change — any third party can convert
that transient failure into a permanent denial (`Accepted=false`,
`Denied=true`, reason stored), even though a later retry would have
succeeded. The proposal's supporters must then re-propose and re-win
the vote from scratch.

**Recommendation:** gate the reject-on-error path (e.g. proposer or
member-only), or make execution failure retryable for a window before
rejection becomes final.

### 5. (Informational) `SafeExecutor` is exported dead code with a fail-open gate

`NewSafeExecutor` wraps an executor and gates execution on
`InAllowedDAOs(cur.Previous().PkgPath())`. The allowlist check returns
`true` when the list is empty (the bootstrap state), so during any
bootstrap window — a fresh chain, a fork, a redeploy — a
`SafeExecutor`-wrapped callback is executable by any caller realm. The
code comments are candid that `SafeExecutor` currently has no call
sites and that the live path deliberately uses `SimpleExecutor`'s
exact-path gate instead. The risk is forward-looking: `NewSafeExecutor`
is public API with a reassuring name, and a future consumer who wraps a
privileged callback in it inherits the fail-open bootstrap behavior.

**Recommendation:** remove `SafeExecutor`, or make its gate fail closed
(exact proxy-path match, like `SimpleExecutor.Execute`) so the safe
name and the safe behavior coincide.

### 6. (Informational) All identity trust is concentrated in `isValidCall` + `OriginCaller`

Membership checks in the impl key on `unsafe.OriginCaller()` — the
transaction origin — rather than on the immediate caller. This is safe
today only because `isValidCall` guarantees the origin *is* the
immediate caller: it requires the threaded realm value to be the
proxy's live `cur` (`IsCurrent()` + package path `gno.land/r/gov/dao`)
and admits only a user realm or the origin's own ephemeral run realm
as the previous frame. The in-code warning is explicit: relaxing
`isValidCall` to admit realm intermediaries would let one member's
vote be cast under another origin. The invariant is correct but
load-bearing and split across two mechanisms (frame checks in the
proxy path, origin checks in the impl); any future "agent voting" or
relayer feature must redesign both together.

**Recommendation:** none required today; treat `isValidCall` and the
`OriginCaller` checks as a single audited unit in future changes.

## Positive observations

- **Executor invocation is properly capability-gated.**
  `SimpleExecutor.Execute` requires a live `cur` whose previous frame
  is exactly `gno.land/r/gov/dao` (or a subpackage), so a reachable
  `func(realm) error` cannot be run with governance identity outside a
  real, voted proposal. The threat model is documented in-code,
  including why the allowlist is the wrong gate for this check.
- **`UpdateImpl` is one-way.** An empty allowlist in an update request
  is ignored rather than stored, so the bootstrap fail-open state can
  never be re-entered; blank and whitespace-padded entries are rejected
  (a `""` entry would match every user realm's empty `PkgPath()`).
- **Caller identity is never taken from parameters.** `UpdateImpl`,
  `AddMember`, and `GetInstance` all check `IsCurrent()` before reading
  `Previous()`, and `GetInstance` is restricted to the loader realm.
- **Proposals are immutable.** `SetProposal` panics on ID override;
  proposal records expose no mutators, and `AllowedDAOs()` returns a
  copy.
- **Hostile-input hygiene is taken seriously:** member addresses are
  bech32-validated before storage (keeping render-injection metachars
  out of the members table), executor error strings are clamped before
  being written to realm storage, and the upgrade grant is rendered
  with `sanitize.InlineCode` so voters see the actual authority being
  granted.
- **Double voting is prevented** via the `AllVotes` store, and votes on
  closed proposals are rejected.

## Verdict

No path was found for a non-member to propose, vote, or execute, and
the executor-invocation gate — the capability that turns a passed vote
into privileged action — is sound. The material issues are governance
integrity issues rather than capability forgeries: vote percentages
are computed against a live, unilaterally expandable electorate with
no snapshot and no expiry (Finding 1); the supermajority parameter
accepts values that would capture or brick the DAO (Finding 2); and
upgrade authority is granted to a proposer-asserted path (Finding 3).
Findings 4–6 are hardening items. All six are fixable without changing
the proxy/impl architecture.
